import AppKit
import Observation
import ServiceManagement

enum CloseBehavior: String, CaseIterable, Identifiable {
    case quit
    case menuBar
    case menuBarHideDock

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quit: "Quit the app"
        case .menuBar: "Keep running in the menu bar"
        case .menuBarHideDock: "Keep running in the menu bar, hide Dock icon"
        }
    }
}

enum MenuBarValue: String, CaseIterable, Identifiable {
    case system, wall, input, battery

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System power"
        case .wall: "Wall power"
        case .input: "Input power"
        case .battery: "Battery power"
        }
    }

    func value(_ s: PowerSample) -> Double {
        switch self {
        case .system: s.system
        case .wall: s.wall
        case .input: s.input
        case .battery: s.battery
        }
    }
}

extension Notification.Name {
    static let appSettingsChanged = Notification.Name("PowerFlow.appSettingsChanged")
}

/// User preferences, persisted in UserDefaults.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let defaults = UserDefaults.standard

    var closeBehavior: CloseBehavior { didSet { save("closeBehavior", closeBehavior.rawValue) } }
    var showMenuBarItem: Bool { didSet { save("showMenuBarItem", showMenuBarItem) } }
    var menuBarValue: MenuBarValue { didSet { save("menuBarValue", menuBarValue.rawValue) } }
    /// Seconds between samples.
    var updateInterval: Double { didSet { save("updateInterval", updateInterval) } }
    var historyMinutes: Int { didSet { save("historyMinutes", historyMinutes) } }
    /// Whether the per-process panel is expanded (remembered across launches).
    var showProcesses: Bool { didSet { save("showProcesses", showProcesses) } }
    /// Averaging window of the process list in seconds; 0 = instant (last sample).
    var processWindow: Double { didSet { save("processWindow", processWindow) } }

    static let processWindows: [(seconds: Double, title: String)] = [
        (0, "Instant"), (2, "2 s"), (5, "5 s"), (10, "10 s"), (30, "30 s"),
        (60, "1 min"), (300, "5 min"), (600, "10 min"),
    ]

    /// The menu bar item is required whenever closing the window keeps the app running,
    /// otherwise there would be no way back to it.
    var menuBarItemVisible: Bool { closeBehavior != .quit || showMenuBarItem }

    private init() {
        closeBehavior = CloseBehavior(rawValue: defaults.string(forKey: "closeBehavior") ?? "") ?? .menuBarHideDock
        showMenuBarItem = defaults.object(forKey: "showMenuBarItem") as? Bool ?? true
        menuBarValue = MenuBarValue(rawValue: defaults.string(forKey: "menuBarValue") ?? "") ?? .system
        let interval = defaults.double(forKey: "updateInterval")
        updateInterval = [1, 2, 5].contains(interval) ? interval : 1
        let minutes = defaults.integer(forKey: "historyMinutes")
        historyMinutes = [3, 10, 30].contains(minutes) ? minutes : 3
        showProcesses = defaults.bool(forKey: "showProcesses")
        let window = defaults.double(forKey: "processWindow")
        processWindow = Self.processWindows.contains { $0.seconds == window } ? window : 0
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: key)
        NotificationCenter.default.post(name: .appSettingsChanged, object: self)
    }

    // MARK: Launch at login (system-managed, not stored here)

    var launchAtLogin: Bool {
        get {
            access(keyPath: \.launchAtLoginRevision)
            return SMAppService.mainApp.status == .enabled
        }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                launchAtLoginError = nil
            } catch {
                launchAtLoginError = error.localizedDescription
            }
            launchAtLoginRevision += 1
        }
    }

    var launchAtLoginError: String?
    private var launchAtLoginRevision = 0
}
