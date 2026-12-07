import AppKit
import SwiftUI

/// Plain AppKit status item. (SwiftUI's MenuBarExtra re-renders its label through an
/// appearance/KVO loop on every change, which costs far more CPU than this whole app should.)
@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let model: PowerModel
    private let settings = AppSettings.shared
    private var settingsObserver: NSObjectProtocol?
    private var lastTitle = ""
    private var lastIconName = ""
    private var smoothed: Double?

    private let wallItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let systemItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let batteryItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    init(model: PowerModel) {
        self.model = model
        super.init()

        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        let menu = NSMenu()
        menu.delegate = self
        for i in [wallItem, systemItem, batteryItem] { i.isEnabled = false; menu.addItem(i) }
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show Power Flow", action: #selector(showWindow), keyEquivalent: "o")
        show.target = self
        menu.addItem(show)
        let prefs = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Power Flow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu

        item.isVisible = settings.menuBarItemVisible
        update(model.latest)
        model.onSample = { [weak self] s in self?.update(s) }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .appSettingsChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
    }

    private func settingsChanged() {
        item.isVisible = settings.menuBarItemVisible
        smoothed = nil
        lastTitle = ""
        update(model.latest)
    }

    private func update(_ s: PowerSample) {
        guard item.isVisible else { return }
        let raw = settings.menuBarValue.value(s)
        // Light smoothing keeps the menu bar calm; redrawing a status item re-snapshots it per display.
        let v = smoothed.map { $0 * 0.5 + raw * 0.5 } ?? raw
        smoothed = v
        let sign = settings.menuBarValue == .battery && v <= -0.5 ? "−" : ""
        let title = " " + sign + String(format: "%.0f W", abs(v))
        if title != lastTitle {
            item.button?.title = title
            lastTitle = title
        }
        let iconName = s.adapterConnected ? "bolt.fill" : "battery.75percent"
        if iconName != lastIconName {
            let img = NSImage(systemSymbolName: iconName, accessibilityDescription: "Power")
            img?.isTemplate = true
            item.button?.image = img
            lastIconName = iconName
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let s = model.latest
        wallItem.title = s.adapterConnected ? "Wall: \(Fmt.watts(s.wall))" : "Wall: not connected"
        systemItem.title = "System: \(Fmt.watts(s.system))"
        let sign = s.battery < -0.05 ? "−" : (s.battery > 0.05 ? "+" : "")
        batteryItem.title = "Battery: \(sign)\(Fmt.watts(s.battery)) · \(s.batteryPercent) %"
    }

    @objc private func showWindow() { WindowOpener.showMain() }
    @objc private func showSettings() { WindowOpener.showSettings() }
}
