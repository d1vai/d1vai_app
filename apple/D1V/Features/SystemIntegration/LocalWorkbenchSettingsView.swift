#if os(macOS)
import SwiftUI

/// Settings > Local Workbench: the system integrations of the direct build.
struct LocalWorkbenchSettingsView: View {
    @AppStorage(SystemIntegrationSettings.showMenuBarExtra) private var showMenuBarExtra = true
    @AppStorage(SystemIntegrationSettings.notifications) private var notifications = true
    @AppStorage(SystemIntegrationSettings.requireTouchID) private var requireTouchID = false
    @AppStorage(SystemIntegrationSettings.onDeviceTitles) private var onDeviceTitles = true
    @AppStorage(SystemIntegrationSettings.spotlight) private var spotlight = true
    @AppStorage(SystemIntegrationSettings.computerUse) private var computerUse = true

    @State private var daemonState = DaemonLoginItem.State.off
    @State private var daemonError: String?
    @Environment(AppEnvironment.self) private var environment

    private var center: SystemIntegrationCenter { .shared }

    var body: some View {
        Form {
            Section {
                Toggle("Show background tasks in the menu bar", isOn: $showMenuBarExtra)
                Toggle("Notify about approvals and finished work", isOn: $notifications)
                Toggle("Show sessions in Spotlight", isOn: $spotlight)
            }
            Section {
                Toggle("Require Touch ID to allow commands outside the project or always-allow grants", isOn: $requireTouchID)
            } footer: {
                Text(DeviceOwnerAuthenticator.hasBiometrics
                     ? "Applies to Allow Always and to approvals the agent flags as dangerous."
                     : "This Mac has no Touch ID set up, so your login password is asked for instead.")
            }
            Section {
                Toggle("Generate session titles on this Mac", isOn: $onDeviceTitles)
                    .disabled(!SessionTitleProvider.isModelAvailable)
            } footer: {
                if SessionTitleProvider.isModelAvailable {
                    Text("Titles are written by the on-device model; nothing is sent to the cloud for them.")
                } else {
                    Text("Needs macOS 26 or later with Apple Intelligence turned on. Until then, titles come from the cloud model.")
                }
            }
            ComputerUseSettingsSection(enabled: $computerUse)
            BrowserSettingsSection(store: environment.localAgent)
            VoiceControlSettingsSection()
            Section {
                Toggle("Keep sessions running when D1V is closed", isOn: daemonBinding)
                    .disabled(daemonState == .notPackaged)
                if daemonState == .needsApproval {
                    Button("Allow in Login Items…") { DaemonLoginItem.openSystemSettings() }
                }
            } footer: {
                if let daemonError {
                    Text(verbatim: daemonError).foregroundStyle(.red)
                } else if daemonState == .notPackaged {
                    Text("This build does not include the background agent yet.")
                } else {
                    Text("The local agent starts at login and keeps background tasks running after you quit D1V.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { daemonState = DaemonLoginItem.currentState }
        .onChange(of: onDeviceTitles) { center.settingsChanged() }
        .onChange(of: spotlight) { center.settingsChanged() }
        .onChange(of: computerUse) { center.settingsChanged() }
    }

    private var daemonBinding: Binding<Bool> {
        Binding {
            daemonState == .on || daemonState == .needsApproval
        } set: { enabled in
            do {
                try DaemonLoginItem.setEnabled(enabled)
                daemonError = nil
            } catch {
                daemonError = error.localizedDescription
            }
            daemonState = DaemonLoginItem.currentState
        }
    }
}
#endif
