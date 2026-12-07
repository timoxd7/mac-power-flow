import SwiftUI

/// Lets AppKit code (the status item) reopen the SwiftUI window after it was closed.
@MainActor
enum WindowOpener {
    static var open: OpenWindowAction?
    static weak var mainWindow: NSWindow?

    static func showMain() {
        NSApp.setActivationPolicy(.regular)
        if let w = mainWindow, w.isVisible || w.isMiniaturized {
            w.deminiaturize(nil)
            w.makeKeyAndOrderFront(nil)
        } else {
            open?(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    static func showSettings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
}

/// Reports the NSWindow hosting a SwiftUI view.
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = window { onWindow?(w) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = PowerModel()
    private var statusBar: StatusBarController?
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBar = StatusBarController(model: model)
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let window, window === WindowOpener.mainWindow else { return }
                AppDelegate.mainWindowWillClose()
            }
        }
    }

    private static func mainWindowWillClose() {
        switch AppSettings.shared.closeBehavior {
        case .quit:
            // Let the close finish first, then quit.
            DispatchQueue.main.async { NSApp.terminate(nil) }
        case .menuBar:
            break
        case .menuBarHideDock:
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Launching the app again (Finder, Spotlight, Dock) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { WindowOpener.showMain() }
        return true
    }
}

@main
struct PowerFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Power Flow", id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 980, minHeight: 600)
        }
        .defaultSize(width: 1020, height: 660)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsView()
        }
    }
}

struct ContentView: View {
    var model: PowerModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let s = model.sample
        VStack(spacing: 0) {
            if s.hasBattery {
                FlowDiagram(sample: s, scale: model.scale)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                    .frame(minHeight: 400)
            } else {
                ContentUnavailableView("No power telemetry",
                                       systemImage: "bolt.slash",
                                       description: Text("This Mac does not expose battery power telemetry."))
                    .frame(minHeight: 330)
            }

            Divider()

            HistoryChart(history: model.history, minutes: AppSettings.shared.historyMinutes)
                .frame(height: 130)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Divider()

            StatsFooter(sample: s)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .background(.background)
        .background(WindowReader { WindowOpener.mainWindow = $0 })
        .onAppear {
            WindowOpener.open = openWindow
            NSApp.setActivationPolicy(.regular)
        }
    }
}

struct StatsFooter: View {
    var sample: PowerSample
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let s = sample
        HStack(spacing: 18) {
            stat("Input", s.adapterConnected && s.inputVolts > 0
                 ? String(format: "%.1f V × %.2f A", s.inputVolts, s.inputAmps) : "—")
            stat("Battery", String(format: "%.2f V × %+.2f A", s.batteryVolts, s.batteryAmps))
            if s.healthPercent > 0 { stat("Health", "\(s.healthPercent) %") }
            if s.cycleCount > 0 { stat("Cycles", "\(s.cycleCount)") }
            Spacer()
            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Settings")
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}
