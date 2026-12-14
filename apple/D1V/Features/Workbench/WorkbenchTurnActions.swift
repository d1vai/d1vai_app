#if os(macOS)
import AVFoundation
import AppKit
import NaturalLanguage
import SwiftUI

/// Which answer the pointer is over. Only the action bars read it, so moving the pointer over
/// the transcript redraws them and nothing else.
@MainActor
@Observable
final class TurnHoverState {
    /// `-workbench.alwaysShowTurnActions YES`: the actions stay visible, for screenshots and UI checks.
    static let alwaysVisible = UserDefaults.standard.bool(forKey: "workbench.alwaysShowTurnActions")

    private(set) var endSeq: UInt64?
    @ObservationIgnored private var clearing: Task<Void, Never>?

    func set(_ seq: UInt64, inside: Bool) {
        clearing?.cancel()
        if inside {
            if endSeq != seq { endSeq = seq }
        } else {
            // The pointer crosses the gaps between the rows of one answer: wait before hiding.
            clearing = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, let self, self.endSeq == seq else { return }
                self.endSeq = nil
            }
        }
    }
}

/// Reads an answer aloud; one answer at a time across the app.
@MainActor
@Observable
final class AnswerSpeaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = AnswerSpeaker()

    struct Key: Equatable {
        let sessionId: LocalSessionID
        let seq: UInt64
    }

    private(set) var speaking: Key?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()

    override private init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggle(_ key: Key, text: String) {
        if speaking == key {
            stop()
            return
        }
        stop()
        let spoken = LocalTurnAnswer.spoken(text)
        guard !spoken.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: spoken)
        // A voice in the answer's own language, whatever the Mac's language is.
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(spoken.prefix(600)))
        if let language = recognizer.dominantLanguage, let voice = Self.voice(for: language) {
            utterance.voice = voice
        }
        speaking = key
        synthesizer.speak(utterance)
    }

    func stop() {
        speaking = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    private static func voice(for language: NLLanguage) -> AVSpeechSynthesisVoice? {
        let code: String
        switch language {
        case .simplifiedChinese: code = "zh-CN"
        case .traditionalChinese: code = "zh-TW"
        default: code = language.rawValue
        }
        if let voice = AVSpeechSynthesisVoice(language: code) { return voice }
        return AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(code) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if !self.synthesizer.isSpeaking { self.speaking = nil }
        }
    }
}

/// The line under a finished answer, shown while the pointer is over the answer: copy, fork
/// from here, read aloud, ask in a side chat, then how long the turn took and what it used.
struct TurnActionBar: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let endSeq: UInt64
    let detail: String?
    let hover: TurnHoverState

    @State private var copied = false
    @State private var forking = false

    private var speaker: AnswerSpeaker { .shared }
    private var key: AnswerSpeaker.Key { .init(sessionId: sessionId, seq: endSeq) }

    var body: some View {
        let isSpeaking = speaker.speaking == key
        let visible = hover.endSeq == endSeq || isSpeaking || forking || TurnHoverState.alwaysVisible
        let session = store.session(sessionId)
        // A subagent's session or a side chat is not forked and has no side chat of its own.
        let isMain = session.map { $0.parentId == nil && !$0.isSide } ?? false
        let center = ComposerCenter.shared
        HStack(spacing: 2) {
            action(copied ? "checkmark" : "doc.on.doc", help: Text("Copy")) {
                let text = answerText
                guard !text.isEmpty else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
            if isMain, center.supports(LocalMethod.sessionsFork) {
                action("arrow.triangle.branch", label: Text("Fork from here"),
                       help: Text("Fork from here\nStarts a new session from this point. This one stays as it is.")) {
                    guard !forking else { return }
                    forking = true
                    Task {
                        defer { forking = false }
                        do {
                            try await store.forkSession(sessionId, throughSeq: endSeq)
                        } catch {
                            center.noteFailure(error, method: LocalMethod.sessionsFork)
                            center.state(for: sessionId, store: store).error = error.localizedDescription
                        }
                    }
                }
                .disabled(forking || !store.connection.isConnected)
            }
            action(isSpeaking ? "stop.fill" : "speaker.wave.2", help: isSpeaking ? Text("Stop reading") : Text("Read aloud")) {
                speaker.toggle(key, text: answerText)
            }
            if isMain, center.supports(LocalMethod.sessionsSide) {
                action("bubble.left.and.text.bubble.right", help: Text("Ask in side chat")) {
                    center.startSideChat(for: sessionId)
                }
            }
            if let detail {
                Text(verbatim: detail)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .padding(.leading, 6)
            }
        }
        .padding(.leading, -5)
        .opacity(visible ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: visible)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hover.set(endSeq, inside: $0) }
    }

    private var answerText: String {
        LocalTurnAnswer.text(endingAt: endSeq, in: store.transcriptItems(for: sessionId))
    }

    private func action(_ systemImage: String, label: Text? = nil, help: Text, perform: @escaping () -> Void) -> some View {
        TurnActionButton(systemImage: systemImage, label: label, help: help, perform: perform)
    }
}

/// One of the user's messages with its actions, shown while the pointer is over it: when it was
/// sent, fork from here, edit and copy. Fork and edit wait for the agent to finish.
struct UserMessageRow<Bubble: View>: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let item: LocalTranscriptItem
    let text: String
    @ViewBuilder let bubble: () -> Bubble

    @State private var hovered = false
    @State private var copied = false
    @State private var busy = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            bubble()
            let visible = hovered || busy || TurnHoverState.alwaysVisible
            actions
                .opacity(visible ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: visible)
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        // The line of actions takes room only under the pointer's message, not between rows.
        .padding(.bottom, -10)
    }

    @ViewBuilder
    private var actions: some View {
        let session = store.session(sessionId)
        let isMain = session.map { $0.parentId == nil && !$0.isSide } ?? false
        let working = session?.state == .running
        let center = ComposerCenter.shared
        let canFork = isMain && center.supports(LocalMethod.sessionsFork)
        HStack(spacing: 2) {
            Text(Date(timeIntervalSince1970: TimeInterval(item.at) / 1000), format: .relative(presentation: .named))
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .padding(.trailing, 6)
            if canFork {
                let endSeq = LocalTurnAnswer.endSeq(afterMessage: item.seq, in: store.transcriptItems(for: sessionId))
                TurnActionButton(systemImage: "arrow.triangle.branch", label: Text("Fork from here"),
                                 help: endSeq == nil
                                     ? Text("Fork is unavailable while the agent is working")
                                     : Text("Fork from here\nStarts a new session from this point. This one stays as it is.")) {
                    fork(through: endSeq, draft: nil)
                }
                .disabled(endSeq == nil || busy)
                TurnActionButton(systemImage: "pencil", label: Text("Edit"),
                                 help: working
                                     ? Text("Edit is unavailable while the agent is working")
                                     : Text("Edit\nOpens a new session from before this message, with the message ready to change and send. This one stays as it is.")) {
                    fork(through: item.seq > 0 ? item.seq - 1 : 0, draft: text)
                }
                .disabled(working || busy)
            }
            TurnActionButton(systemImage: copied ? "checkmark" : "doc.on.doc", help: Text("Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
        }
    }

    private func fork(through seq: UInt64?, draft: String?) {
        guard let seq, !busy, store.connection.isConnected else { return }
        busy = true
        let center = ComposerCenter.shared
        Task {
            defer { busy = false }
            do {
                // The new session is selected by the store; its composer picks the draft up.
                let fork = try await store.forkSession(sessionId, throughSeq: seq, select: draft == nil)
                if let draft {
                    NewSessionCenter.shared.composerDrafts[fork.id] = draft
                    store.selectedSessionId = fork.id
                }
            } catch {
                center.noteFailure(error, method: LocalMethod.sessionsFork)
                center.state(for: sessionId, store: store).error = error.localizedDescription
            }
        }
    }
}

struct TurnActionButton: View {
    let systemImage: String
    var label: Text?
    let help: Text
    let perform: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: perform) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(TurnActionButtonStyle())
        .help(help)
        .accessibilityLabel(label ?? help)
    }
}

private struct TurnActionButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovered ? WorkbenchTheme.text : WorkbenchTheme.secondaryText)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(WorkbenchTheme.text.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0)))
            .onHover { hovered = $0 }
    }
}
#endif
