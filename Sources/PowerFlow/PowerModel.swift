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

    @ObservationIgnored var onSample: ((PowerSample) -> Void)?
    @ObservationIgnored private(set) var latest = PowerSample()
    @ObservationIgnored private var backgroundHistory = History(capacity: 180)
    @ObservationIgnored private var backgroundScale: Double = 60
    @ObservationIgnored private let reader = PowerReader()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var windowVisible = true
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        tick()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t

        let nc = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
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
    }
}
