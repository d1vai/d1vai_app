#if os(macOS)
import SwiftUI

/// Settings › Local Workbench › Computer Use: the switch, and the two macOS permissions with
/// their state and a button each. Rechecked whenever D1V comes back to the front (the user
/// grants them in System Settings).
struct ComputerUseSettingsSection: View {
    @Binding var enabled: Bool
    @State private var accessibility = ComputerUsePermission.accessibility.isGranted
    @State private var screenRecording = ComputerUsePermission.screenRecording.isGranted

    var body: some View {
        Section {
            Toggle("Let agents use apps on this Mac", isOn: $enabled)
            if enabled {
                row(.accessibility, granted: accessibility, title: "Accessibility",
                    detail: "Read windows and act in them.")
                row(.screenRecording, granted: screenRecording, title: "Screen Recording",
                    detail: "Take pictures of windows. Optional.")
            }
        } header: {
            Text("Computer Use")
        } footer: {
            Text("Agents work in other apps in the background: your cursor, keyboard and windows stay yours. Each app needs your approval once per session; terminals, password managers and D1V itself are never used. The window being used gets an orange outline with a Stop button.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onAppear(perform: refresh)
    }

    private func row(_ permission: ComputerUsePermission, granted: Bool, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("Allowed").foregroundStyle(.secondary)
            } else {
                Button("Allow…") {
                    permission.request()
                }
            }
        }
    }

    private func refresh() {
        accessibility = ComputerUsePermission.accessibility.isGranted
        screenRecording = ComputerUsePermission.screenRecording.isGranted
    }
}
#endif
