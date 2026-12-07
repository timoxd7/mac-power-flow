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
