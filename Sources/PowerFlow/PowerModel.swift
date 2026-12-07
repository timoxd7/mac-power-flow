import AppKit
import Observation

/// Fixed-capacity ring buffer of samples for the history chart.
struct History {
    let capacity: Int
    private(set) var items: [PowerSample] = []
    private var head = 0

    init(capacity: Int) {
        self.capacity = capacity
        items.reserveCapacity(capacity)
    }

    mutating func append(_ s: PowerSample) {
        if items.count < capacity {
            items.append(s)
        } else {
            items[head] = s
            head = (head + 1) % capacity
        }
    }

    /// A copy with a new capacity, keeping the newest samples.
    func resized(to newCapacity: Int) -> History {
        var h = History(capacity: newCapacity)
        var all: [PowerSample] = []
        forEach { _, s in all.append(s) }
        for s in all.suffix(newCapacity) { h.append(s) }
        return h
    }

    /// Samples oldest → newest.
    func forEach(_ body: (Int, PowerSample) -> Void) {
        let n = items.count
        for i in 0..<n { body(i, items[(head + i) % n]) }
    }
}

@MainActor
@Observable
final class PowerModel {
    /// What the window shows. Only published while the window is visible, so a hidden or
    /// occluded window costs nothing; sampling and history continue in the background.
    private(set) var sample = PowerSample()
    private(set) var history = History(capacity: 180)
    /// Largest flow seen recently; used to scale band widths.
    private(set) var scale: Double = 60
    /// Per-process attribution; only sampled while the process panel is shown and visible.
    private(set) var processes = ProcessSnapshot()
    private(set) var processesReady = false
    /// Seconds of data behind the current process averages (may be less than the window at first).
    private(set) var processCoverage: Double = 0
    @ObservationIgnored private var processIntervals: [ProcessMonitor.Interval] = []
    @ObservationIgnored private var processWindowApplied: Double = 0
    @ObservationIgnored private let processMonitor = ProcessMonitor()

    @ObservationIgnored var onSample: ((PowerSample) -> Void)?
    @ObservationIgnored private(set) var latest = PowerSample()
    @ObservationIgnored private var backgroundHistory = History(capacity: 180)
    @ObservationIgnored private var backgroundScale: Double = 60
    @ObservationIgnored private let reader = PowerReader()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var windowVisible = true
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    @ObservationIgnored private var interval: Double = 0


    private static var historyCapacity: Int {
        let s = AppSettings.shared
        return max(10, Int((Double(s.historyMinutes * 60) / s.updateInterval).rounded()))
    }

    init() {
        backgroundHistory = History(capacity: Self.historyCapacity)
        history = backgroundHistory
        tick()
        applySettings()

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .appSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        })
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
        }
    }

    private func applySettings() {
        let settings = AppSettings.shared
        if settings.processWindow != processWindowApplied {
            processWindowApplied = settings.processWindow
            aggregateProcesses()
        }
        if settings.updateInterval != interval {
            interval = settings.updateInterval
            timer?.invalidate()
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            t.tolerance = min(0.5, interval * 0.15)
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        let capacity = Self.historyCapacity
        if capacity != backgroundHistory.capacity {
            backgroundHistory = backgroundHistory.resized(to: capacity)
            if windowVisible { publish() }
        }
    }

    private func updateVisibility() {
        // The main window is the only titled window we own.
        let visible = NSApp.windows.contains {
            $0.styleMask.contains(.titled) && $0.isVisible && $0.occlusionState.contains(.visible)
        }
        guard visible != windowVisible else { return }
        windowVisible = visible
        if visible { publish() }
    }

    private func publish() {
        sample = latest
        history = backgroundHistory
        scale = backgroundScale
    }

    private func sampleProcesses(_ s: PowerSample) {
        guard AppSettings.shared.showProcesses, windowVisible else {
            if processesReady || !processIntervals.isEmpty {
                processMonitor.reset()
                processIntervals.removeAll()
                processesReady = false
                processes = ProcessSnapshot()
                processCoverage = 0
            }
            return
        }
        let cpu = s.components.first { $0.kind == .cpu }?.watts ?? 0
        let gpu = s.components.first { $0.kind == .gpu }?.watts ?? 0
        let helper = HelperManager.shared
        if helper.isAvailable {
            helper.sample { [weak self] readings in
                guard let self else { return }
                // Fall back to local counters for this tick if the helper didn't answer.
                self.record(self.processMonitor.measure(cpuWatts: cpu, gpuWatts: gpu, readings: readings))
                if readings == nil { helper.refresh() }
            }
        } else {
            record(processMonitor.measure(cpuWatts: cpu, gpuWatts: gpu))
        }
    }

    private func record(_ interval: ProcessMonitor.Interval?) {
        guard let interval, AppSettings.shared.showProcesses else { return }
        processIntervals.append(interval)
        // Keep just enough history for the longest window.
        let maxWindow = AppSettings.processWindows.last!.seconds
        var kept = processIntervals.reduce(0) { $0 + $1.seconds }
        var drop = 0
        while drop < processIntervals.count - 1, kept - processIntervals[drop].seconds >= maxWindow {
            kept -= processIntervals[drop].seconds
            drop += 1
        }
        if drop > 0 { processIntervals.removeFirst(drop) }
        aggregateProcesses()
    }

    /// Recomputes the list for the selected averaging window.
    private func aggregateProcesses() {
        guard !processIntervals.isEmpty else { return }
        let window = AppSettings.shared.processWindow
        var start = processIntervals.count - 1
        var covered = processIntervals[start].seconds
        while window > 0, start > 0, covered + processIntervals[start - 1].seconds <= window + 0.5 {
            start -= 1
            covered += processIntervals[start].seconds
        }
        processes = processMonitor.aggregate(processIntervals[start...])
        processCoverage = covered
        processesReady = true
    }

    /// Called when the panel is opened so the first numbers appear after one interval.
    func processPanelChanged() {
        sampleProcesses(latest)
    }

    private func tick() {
        let s = reader.read()
        latest = s
        backgroundHistory.append(s)
        let peak = max(s.wall, s.input, s.system, abs(s.battery))
        // Scale to the source rating when present, otherwise to the recent peak (min 40 W).
        let target = max(Double(s.adapterWatts), peak * 1.1, 40)
        backgroundScale = target > backgroundScale ? target : backgroundScale * 0.98 + target * 0.02
        onSample?(s)
        if windowVisible { publish() }
        sampleProcesses(s)
    }
}
