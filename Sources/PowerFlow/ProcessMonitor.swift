import AppKit
import Darwin
import IOKit

/// Power attributed to one process over the last interval.
struct ProcessPower: Identifiable, Equatable {
    var pid: pid_t
    var name: String
    /// Enclosing app bundle name for helpers ("Google Chrome" for a renderer), nil for the app itself.
    var appName: String?
    var appPath: String?
    /// For interpreters (python, node, …): the script or module being run.
    var detail: String?
    var cpuPercent: Double
    /// Measured CPU energy rate; nil when the process can't be read without root.
    var cpuWatts: Double?
    var gpuWatts: Double
    var total: Double { (cpuWatts ?? 0) + gpuWatts }
    var id: pid_t { pid }
}

struct ProcessSnapshot: Equatable {
    var processes: [ProcessPower] = []
    /// CPU power that couldn't be attributed (root / other users' processes, kernel).
    var unattributedCPU: Double = 0
    var unreadableCount = 0
    var isEmpty: Bool { processes.isEmpty && unattributedCPU == 0 }
}

/// Attributes live CPU and GPU power to processes.
/// - CPU: per-process energy counters (`ri_energy_nj` from `proc_pid_rusage`), readable for the
///   user's own processes. The rest of the measured CPU power stays unattributed.
/// - GPU: the measured GPU power, split by each process's share of GPU time
///   (`AppUsage.accumulatedGPUTime` of the GPU driver's user clients).
final class ProcessMonitor {
    /// Cumulative per-process counters (energy in nJ, CPU time in mach units).
    struct Counters { var energy: UInt64; var cpuTime: UInt64 }

    private var previousCPU: [pid_t: Counters] = [:]
    private var previousGPU: [pid_t: UInt64] = [:]
    private var lastTime: UInt64 = 0
    private var pids = [pid_t](repeating: 0, count: 4096)
    private var pathCache: [pid_t: Identity] = [:]
    private let timebase: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()

    /// Energy one process used during one sampling interval.
    struct Entry {
        /// CPU energy in joules; nil when the process can't be read without root.
        var cpuJoules: Double?
        var gpuJoules: Double
        var cpuSeconds: Double
    }

    /// One sampling interval: per-process energy plus the CPU energy nobody could be credited with.
    struct Interval {
        var seconds: Double
        var entries: [pid_t: Entry]
        var unattributedJoules: Double
        var unreadable: Int
    }

    /// Forget counter baselines (e.g. after the panel was hidden for a while).
    func reset() {
        previousCPU.removeAll()
        previousGPU.removeAll()
        lastTime = 0
    }

    /// Measures the interval since the previous call. `cpuWatts` / `gpuWatts` are the measured
    /// SoC totals for that interval; GPU power is split by GPU time share.
    /// `readings`: counters for all processes from the privileged helper; nil reads locally
    /// (own processes only).
    func measure(cpuWatts: Double, gpuWatts: Double, readings: [pid_t: Counters]? = nil) -> Interval? {
        let now = mach_absolute_time()
        let seconds = lastTime == 0 ? 0 : Double(now - lastTime) * timebase / 1e9
        lastTime = now

        let (currentCPU, unreadable) = readings.map { ($0, 0) } ?? readLocally()
        return finish(seconds: seconds, currentCPU: currentCPU, unreadable: unreadable,
                      cpuWatts: cpuWatts, gpuWatts: gpuWatts)
    }

    private func readLocally() -> ([pid_t: Counters], Int) {
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var currentCPU: [pid_t: Counters] = [:]
        currentCPU.reserveCapacity(count)
        var unreadable = 0
        for i in 0..<max(0, min(count, pids.count)) {
            let pid = pids[i]
            guard pid > 0 else { continue }
            var info = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) == 0
                }
            }
            if ok {
                currentCPU[pid] = Counters(energy: info.ri_energy_nj, cpuTime: info.ri_user_time + info.ri_system_time)
            } else {
                unreadable += 1
            }
        }

        return (currentCPU, unreadable)
    }

    private func finish(seconds: Double, currentCPU: [pid_t: Counters], unreadable: Int,
                        cpuWatts: Double, gpuWatts: Double) -> Interval? {
        let currentGPU = gpuTimes()
        defer {
            previousCPU = currentCPU
            previousGPU = currentGPU
        }
        guard seconds > 0.2 else { return nil }

        var gpuDelta: [pid_t: Double] = [:]
        var gpuDeltaSum = 0.0
        for (pid, t) in currentGPU {
            let d = Double(t &- (previousGPU[pid] ?? t))
            if d > 0, d < seconds * 1e9 * 4 { gpuDelta[pid] = d; gpuDeltaSum += d }
        }
        let gpuJoulesTotal = gpuWatts * seconds

        var entries: [pid_t: Entry] = [:]
        var attributedCPU = 0.0
        for (pid, cur) in currentCPU {
            guard let prev = previousCPU[pid] else { continue }
            let cpuJ = Double(cur.energy &- prev.energy) / 1e9
            let cpuSec = Double(cur.cpuTime &- prev.cpuTime) * timebase / 1e9
            guard cpuJ.isFinite, cpuJ >= 0, cpuJ < 500 * seconds else { continue }
            attributedCPU += cpuJ
            let gpuJ = gpuDeltaSum > 0 ? gpuJoulesTotal * (gpuDelta[pid] ?? 0) / gpuDeltaSum : 0
            // Skip processes that did (almost) nothing to keep long windows small.
            if cpuJ + gpuJ >= 0.0005 {
                entries[pid] = Entry(cpuJoules: cpuJ, gpuJoules: gpuJ, cpuSeconds: cpuSec)
                remember(pid)
            }
        }
        // GPU users whose CPU side we can't read (WindowServer, daemons).
        for (pid, d) in gpuDelta where currentCPU[pid] == nil && gpuDeltaSum > 0 {
            let gpuJ = gpuJoulesTotal * d / gpuDeltaSum
            if gpuJ >= 0.0005 {
                entries[pid] = Entry(cpuJoules: nil, gpuJoules: gpuJ, cpuSeconds: 0)
                remember(pid)
            }
        }
        return Interval(seconds: seconds, entries: entries,
                        unattributedJoules: max(0, cpuWatts * seconds - attributedCPU),
                        unreadable: unreadable)
    }

    /// Average power per process over the given intervals (energy ÷ covered time), so short
    /// spikes and processes that already exited still count.
    func aggregate<C: BidirectionalCollection>(_ intervals: C, limit: Int = 60) -> ProcessSnapshot where C.Element == Interval {
        let total = intervals.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return ProcessSnapshot() }
        var sums: [pid_t: Entry] = [:]
        var unattributed = 0.0
        for interval in intervals {
            unattributed += interval.unattributedJoules
            for (pid, e) in interval.entries {
                var acc = sums[pid] ?? Entry(cpuJoules: nil, gpuJoules: 0, cpuSeconds: 0)
                if let c = e.cpuJoules { acc.cpuJoules = (acc.cpuJoules ?? 0) + c }
                acc.gpuJoules += e.gpuJoules
                acc.cpuSeconds += e.cpuSeconds
                sums[pid] = acc
            }
        }
        // Identities are only needed for processes still inside the window.
        pathCache = pathCache.filter { sums[$0.key] != nil }

        var rows: [ProcessPower] = []
        rows.reserveCapacity(sums.count)
        for (pid, e) in sums {
            let cpuW = e.cpuJoules.map { $0 / total }
            let gpuW = e.gpuJoules / total
            guard (cpuW ?? 0) + gpuW >= 0.005 else { continue }
            rows.append(makeRow(pid: pid, cpuPercent: e.cpuSeconds / total * 100, cpuWatts: cpuW, gpuWatts: gpuW))
        }
        rows.sort { $0.total > $1.total }
        return ProcessSnapshot(processes: Array(rows.prefix(limit)),
                               unattributedCPU: unattributed / total,
                               unreadableCount: intervals.last?.unreadable ?? 0)
    }

    /// Resolve names while the process is alive; averaged rows may outlive it.
    private func remember(_ pid: pid_t) {
        if pathCache[pid] == nil { _ = identity(pid) }
    }

    private struct Identity { var name: String; var appName: String?; var appPath: String?; var detail: String? }

    private static let interpreters: Set<String> = [
        "python", "python3", "node", "ruby", "perl", "java", "bash", "zsh", "sh", "deno", "bun", "php", "lua", "dotnet", "Python",
    ]

    /// First meaningful argument of an interpreter's command line, e.g. "train.py" or "-m http.server".
    private static func scriptName(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size, buf[i] != 0 { i += 1 }      // exec path
        while i < size, buf[i] == 0 { i += 1 }      // padding
        var args: [String] = []
        while i < size, args.count < Int(argc) {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        var rest = args.dropFirst()
        while let a = rest.first, a.hasPrefix("-") {
            rest = rest.dropFirst()
            if a == "-m" || a == "-c", let next = rest.first { return a + " " + String(next.prefix(40)) }
        }
        return rest.first.map { ($0 as NSString).lastPathComponent }
    }

    private func makeRow(pid: pid_t, cpuPercent: Double, cpuWatts: Double?, gpuWatts: Double) -> ProcessPower {
        let info = identity(pid)
        return ProcessPower(pid: pid, name: info.name, appName: info.appName, appPath: info.appPath,
                            detail: info.detail, cpuPercent: cpuPercent, cpuWatts: cpuWatts, gpuWatts: gpuWatts)
    }

    private func identity(_ pid: pid_t) -> Identity {
        if let cached = pathCache[pid] { return cached }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        var path = len > 0 ? String(cString: buf) : ""
        var name = (path as NSString).lastPathComponent
        if name.isEmpty {
            var nameBuf = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuf, UInt32(nameBuf.count))
            name = String(cString: nameBuf)
            if name.isEmpty { name = pid == 0 ? "kernel_task" : "pid \(pid)" }
            path = ""
        }
        // Outermost .app bundle containing the executable.
        var appPath: String?
        if let range = path.range(of: ".app/") {
            appPath = String(path[..<range.lowerBound]) + ".app"
        }
        var appName = appPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        if let running = NSRunningApplication(processIdentifier: pid), let localized = running.localizedName {
            name = localized
            if appName == localized { appName = nil }
        }
        if appName == name { appName = nil }
        let exe = (path as NSString).lastPathComponent
        let isInterpreter = Self.interpreters.contains(exe) || exe.hasPrefix("python") || exe.hasPrefix("node")
        var detail = isInterpreter ? Self.scriptName(pid) : nil
        // Inline-code children (multiprocessing workers, `-c ...`) are named after their parent's script.
        if let d = detail, d.hasPrefix("-c ") {
            var bsd = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size,
               let parent = Self.scriptName(pid_t(bsd.pbi_ppid)), !parent.hasPrefix("-c ") {
                detail = "worker of " + parent
            } else {
                detail = "inline code"
            }
        }
        let result = Identity(name: name, appName: appName, appPath: appPath, detail: detail)
        pathCache[pid] = result
        return result
    }

    /// Accumulated GPU time (ns) per pid, summed over the GPU driver's user clients.
    private func gpuTimes() -> [pid_t: UInt64] {
        var result: [pid_t: UInt64] = [:]
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else {
            return result
        }
        defer { IOObjectRelease(services) }
        while case let service = IOIteratorNext(services), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let client = IOIteratorNext(children), client != IO_OBJECT_NULL {
                defer { IOObjectRelease(client) }
                guard let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                      creator.hasPrefix("pid "),
                      let pid = pid_t(creator.dropFirst(4).prefix { $0.isNumber }),
                      let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? [[String: Any]]
                else { continue }
                for entry in usage {
                    if let t = (entry["accumulatedGPUTime"] as? NSNumber)?.uint64Value {
                        result[pid, default: 0] &+= t
                    }
                }
            }
        }
        return result
    }
}
