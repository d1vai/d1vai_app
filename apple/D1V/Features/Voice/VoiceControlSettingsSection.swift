#if os(macOS)
import AVFoundation
import Speech
import SwiftUI

/// Settings › Local Workbench › Voice Control: the switch, the key, the language, the three
/// permissions, and how the last sentence went.
struct VoiceControlSettingsSection: View {
    @AppStorage(SystemIntegrationSettings.voiceControl) private var enabled = false
    @AppStorage(SystemIntegrationSettings.voiceHotkey) private var hotkey = VoiceHotkey.fn.rawValue
    @AppStorage(SystemIntegrationSettings.voiceLanguage) private var language = "auto"
    @AppStorage(SystemIntegrationSettings.voiceAgent) private var agent = true

    @State private var microphone = VoiceSpeechRecognizer.microphoneStatus == .authorized
    @State private var speech = VoiceSpeechRecognizer.speechStatus == .authorized
    @State private var accessibility = ComputerUsePermission.accessibility.isGranted
    @State private var globeKeyAction = VoiceControlSettingsSection.readGlobeKeyAction()

    private var center: VoiceControlCenter { .shared }

    var body: some View {
        Section {
            Toggle("Dictate and control this Mac by voice", isOn: $enabled)
            if enabled {
                Picker("Key", selection: $hotkey) {
                    Text(verbatim: "fn (🌐)").tag(VoiceHotkey.fn.rawValue)
                    Text("Right Option (⌥)").tag(VoiceHotkey.rightOption.rawValue)
                    Text("Right Command (⌘)").tag(VoiceHotkey.rightCommand.rawValue)
                }
                Picker("Language", selection: $language) {
                    Text("Same as the Mac").tag("auto")
                    ForEach(VoiceSpeechRecognizer.languages, id: \.id) { item in
                        Text(verbatim: item.name).tag(item.id)
                    }
                }
                Toggle("Hand other requests to an agent", isOn: $agent)
                row(granted: microphone, title: "Microphone", detail: "Listens while the key is held, or while hands-free control is on.") { requestSpeech() }
                row(granted: speech, title: "Speech Recognition",
                    detail: center.recognizesOnDevice ? "Recognized on this Mac; no audio is sent anywhere." : "This language is recognized by Apple’s servers.") { requestSpeech() }
                row(granted: accessibility, title: "Accessibility", detail: "See the key in other apps, press keys and controls.") {
                    ComputerUsePermission.accessibility.request()
                }
                if hotkey == VoiceHotkey.fn.rawValue, globeKeyAction != 0 {
                    HStack {
                        Image(systemName: "globe").foregroundStyle(.orange)
                        Text("macOS also acts on the 🌐 key. Set “Press 🌐 key to” to “Do Nothing” in Keyboard settings.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Open…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                if let report = center.lastReport {
                    LabeledContent("Last command") {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(verbatim: "“\(report.transcript)” → \(report.outcome)").lineLimit(2)
                            Text(verbatim: "\(NSLocalizedString(report.route, comment: "")) · \(report.milliseconds) ms")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Voice Control")
        } footer: {
            Text("Hold the key to dictate: your words are pasted where the cursor is. Tap it, then hold it within a second, to give a command: “open Safari”, “new tab”, “scroll down”, “click Sign In”, “search for the weather”, “volume to 30” or “打开微信”. Tap it three times for hands-free voice control that keeps listening; tap three times again, press Esc, click ✕ on the pill or say “stop listening” to turn it off. Commands run on this Mac at once, without a model. Anything else goes to an agent session that uses the computer for you. Quitting an app or pressing a button such as Delete or Send asks first: tap the key (or say “confirm”). Press Esc twice to stop the agent.")
        }
        .onChange(of: enabled) { _, on in
            center.settingsChanged()
            if on { requestSpeech() }
        }
        .onChange(of: hotkey) { center.settingsChanged() }
        .onChange(of: language) { center.settingsChanged() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onAppear(perform: refresh)
    }

    private func row(granted: Bool, title: LocalizedStringKey, detail: LocalizedStringKey, request: @escaping () -> Void) -> some View {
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
                Button("Allow…", action: request)
            }
        }
    }

    private func requestSpeech() {
        Task {
            let allowed = await VoiceSpeechRecognizer.requestAccess()
            refresh()
            if allowed {
                center.settingsChanged()
            } else if VoiceSpeechRecognizer.microphoneStatus == .denied,
                      let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            } else if VoiceSpeechRecognizer.speechStatus == .denied,
                      let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func refresh() {
        microphone = VoiceSpeechRecognizer.microphoneStatus == .authorized
        speech = VoiceSpeechRecognizer.speechStatus == .authorized
        accessibility = ComputerUsePermission.accessibility.isGranted
        globeKeyAction = Self.readGlobeKeyAction()
    }

    /// What macOS does on a press of the globe key: 0 nothing, 1 input source, 2 emoji, 3 dictation.
    static func readGlobeKeyAction() -> Int {
        UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int ?? 0
    }
}
#endif
