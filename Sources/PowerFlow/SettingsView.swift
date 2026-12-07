import SwiftUI

struct SettingsView: View {
    @Bindable var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("When closing the window", selection: $settings.closeBehavior) {
                    ForEach(CloseBehavior.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            } header: {
                Text("Closing behaviour")
            } footer: {
                Text("While running in the menu bar, reopen the window from the menu bar item or by launching the app again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Menu bar") {
                Toggle("Show menu bar item", isOn: Binding(
                    get: { settings.menuBarItemVisible },
                    set: { settings.showMenuBarItem = $0 }
                ))
                .disabled(settings.closeBehavior != .quit)
                .help("Always shown while closing the window keeps the app running.")

                Picker("Shows", selection: $settings.menuBarValue) {
                    ForEach(MenuBarValue.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!settings.menuBarItemVisible)
            }

            Section("Data") {
                Picker("Update every", selection: $settings.updateInterval) {
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                    Text("5 seconds").tag(5.0)
                }
                Picker("History", selection: $settings.historyMinutes) {
                    Text("3 minutes").tag(3)
                    Text("10 minutes").tag(10)
                    Text("30 minutes").tag(30)
                }
            }

            HelperSection()

            Section("General") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                if let error = settings.launchAtLoginError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Optional privileged helper for per-process energy of system processes.
struct HelperSection: View {
    private var helper = HelperManager.shared

    private var statusText: (String, Color) {
        switch helper.status {
        case .notInstalled: ("Not installed", .secondary)
        case .checking: ("Checking…", .secondary)
        case .running: ("Installed and working", .green)
        case .outdated(let v): ("Installed version \(v) is outdated", .orange)
        case .notResponding: ("Installed, but not responding", .red)
        }
    }

    var body: some View {
        Section {
            HStack {
                Circle().fill(statusText.1).frame(width: 8, height: 8)
                Text(statusText.0)
                Spacer()
                if helper.busy {
                    ProgressView().controlSize(.small)
                } else if helper.isInstalled {
                    if helper.status != .running {
                        Button("Reinstall") { helper.install() }
                    }
                    Button("Uninstall") { helper.uninstall() }
                } else {
                    Button("Install…") { helper.install() }
                }
            }
            if let error = helper.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Process details helper (optional)")
        } footer: {
            Text("macOS only lets root read the energy use of system processes (WindowServer, kernel_task, daemons). The helper is a small read-only background service that provides exactly these counters. It runs only while Power Flow asks for them, quits when idle, and needs your administrator password to install or remove.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { helper.refresh() }
    }
}
