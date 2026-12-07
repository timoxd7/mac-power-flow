import SwiftUI

/// Lets AppKit code (the status item) reopen the SwiftUI window after it was closed.
@MainActor
enum WindowOpener {
    static var open: OpenWindowAction?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = PowerModel()
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusBar = StatusBarController(model: model) { WindowOpener.open?(id: "main") }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct PowerFlowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Power Flow", id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 640, minHeight: 540)
        }
        .defaultSize(width: 720, height: 580)
        .windowResizability(.contentMinSize)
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
                    .frame(minHeight: 330)
            } else {
                ContentUnavailableView("No power telemetry",
                                       systemImage: "bolt.slash",
                                       description: Text("This Mac does not expose battery power telemetry."))
                    .frame(minHeight: 330)
            }

            Divider()

            HistoryChart(history: model.history)
                .frame(height: 130)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

            Divider()

            StatsFooter(sample: s)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .background(.background)
        .onAppear { WindowOpener.open = openWindow }
    }
}

struct StatsFooter: View {
    var sample: PowerSample

    var body: some View {
        let s = sample
        HStack(spacing: 18) {
            stat("Input", s.adapterConnected && s.inputVolts > 0
                 ? String(format: "%.1f V × %.2f A", s.inputVolts, s.inputAmps) : "—")
            stat("Battery", String(format: "%.2f V × %+.2f A", s.batteryVolts, s.batteryAmps))
            if s.healthPercent > 0 { stat("Health", "\(s.healthPercent) %") }
            if s.cycleCount > 0 { stat("Cycles", "\(s.cycleCount)") }
            Spacer()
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
