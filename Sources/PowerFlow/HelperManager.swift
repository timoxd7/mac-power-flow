import AppKit
import CSMC
import Observation
import XPC

/// Installs, removes and talks to the optional privileged helper.
///
/// The helper is a launchd on-demand daemon (`/Library/LaunchDaemons/local.powerflow.helper.plist`)
/// that returns every process's energy counters, which macOS only exposes to root. Installing copies
/// it out of the app bundle into root-owned `/Library/PrivilegedHelperTools`, so it can't be replaced
/// by unprivileged code afterwards.
@MainActor
@Observable
final class HelperManager {
    static let shared = HelperManager()

    enum Status: Equatable {
        case notInstalled
        case checking
        case running
        case outdated(installed: Int)
        case notResponding
    }

    private(set) var status: Status = .notInstalled
    private(set) var lastError: String?
    private(set) var busy = false

    /// True when per-process data should come from the helper.
    var isAvailable: Bool { status == .running }

    static let label = POWERFLOW_HELPER_LABEL
    static let expectedVersion = Int(POWERFLOW_HELPER_VERSION)
    private static let installedBinary = "/Library/PrivilegedHelperTools/\(label)"
    private static let installedPlist = "/Library/LaunchDaemons/\(label).plist"

    @ObservationIgnored private var connection: xpc_connection_t?

    private init() {
        refresh()
    }

    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: Self.installedPlist)
            && FileManager.default.fileExists(atPath: Self.installedBinary)
    }

    /// Re-checks installation and whether the helper answers.
    func refresh() {
        guard isInstalled else {
            status = .notInstalled
            return
        }
        if status != .running { status = .checking }
        request(op: "ping") { [weak self] reply in
            guard let self else { return }
            guard let reply else {
                self.status = .notResponding
                return
            }
            let version = Int(xpc_dictionary_get_int64(reply, "version"))
            self.status = version == Self.expectedVersion ? .running : .outdated(installed: version)
        }
    }

    // MARK: Data

    /// Cumulative counters of all processes, or nil if the helper didn't answer.
    func sample(_ completion: @escaping ([pid_t: ProcessMonitor.Counters]?) -> Void) {
        request(op: "sample") { reply in
            guard let reply, xpc_dictionary_get_int64(reply, "version") == Int64(Self.expectedVersion) else {
                completion(nil)
                return
            }
            var length = 0
            guard let bytes = xpc_dictionary_get_data(reply, "data", &length) else {
                completion(nil)
                return
            }
            let stride = MemoryLayout<powerflow_proc_counters>.stride
            let count = length / stride
            var result: [pid_t: ProcessMonitor.Counters] = [:]
            result.reserveCapacity(count)
            let records = bytes.bindMemory(to: powerflow_proc_counters.self, capacity: count)
            for i in 0..<count {
                let r = records[i]
                result[r.pid] = ProcessMonitor.Counters(energy: r.energy_nj, cpuTime: r.cpu_time)
            }
            completion(result)
        }
    }

    private func request(op: String, reply: @escaping (xpc_object_t?) -> Void) {
        let conn = currentConnection()
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(message, "op", op)
        xpc_connection_send_message_with_reply(conn, message, DispatchQueue.main) { response in
            let ok = xpc_get_type(response) == XPC_TYPE_DICTIONARY
            MainActor.assumeIsolated { reply(ok ? response : nil) }
        }
    }

    private func currentConnection() -> xpc_connection_t {
        if let connection { return connection }
        let conn = xpc_connection_create_mach_service(Self.label, DispatchQueue.main,
                                                      UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        xpc_connection_set_event_handler(conn) { [weak self] event in
            // "Interrupted" just means the idle helper exited; launchd restarts it on the next message.
            if xpc_get_type(event) == XPC_TYPE_ERROR, xpc_equal(event, XPC_ERROR_CONNECTION_INVALID) {
                MainActor.assumeIsolated { self?.connection = nil }
            }
        }
        xpc_connection_resume(conn)
        connection = conn
        return conn
    }

    // MARK: Install / uninstall

    func install() {
        let bundle = Bundle.main.bundleURL
        let helper = bundle.appendingPathComponent("Contents/MacOS/PowerFlowHelper").path
        let plist = bundle.appendingPathComponent("Contents/Resources/\(Self.label).plist").path
        guard FileManager.default.fileExists(atPath: helper), FileManager.default.fileExists(atPath: plist) else {
            lastError = "The helper is missing from the app bundle. Rebuild with scripts/build.sh."
            return
        }
        runPrivileged("""
            set -e
            /bin/mkdir -p /Library/PrivilegedHelperTools
            /bin/launchctl bootout system/\(Self.label) 2>/dev/null || true
            /usr/bin/install -m 755 -o root -g wheel \(shellQuote(helper)) \(Self.installedBinary)
            /usr/bin/install -m 644 -o root -g wheel \(shellQuote(plist)) \(Self.installedPlist)
            /bin/launchctl bootstrap system \(Self.installedPlist)
            """, prompt: "Power Flow wants to install its helper to read the energy use of all processes.")
    }

    func uninstall() {
        runPrivileged("""
            /bin/launchctl bootout system/\(Self.label) 2>/dev/null || true
            /bin/rm -f \(Self.installedPlist) \(Self.installedBinary)
            """, prompt: "Power Flow wants to remove its helper.")
    }

    private func runPrivileged(_ script: String, prompt: String) {
        busy = true
        lastError = nil
        if let conn = connection { xpc_connection_cancel(conn); connection = nil }
        let source = "do shell script \"\(appleScriptEscape(script))\" with prompt \"\(appleScriptEscape(prompt))\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error, (error[NSAppleScript.errorNumber] as? Int) != -128 {   // -128 = user cancelled
            lastError = error[NSAppleScript.errorMessage] as? String ?? "Unknown error"
        }
        busy = false
        // launchd needs a moment before the mach service is reachable.
        status = isInstalled ? .checking : .notInstalled
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refresh() }
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
