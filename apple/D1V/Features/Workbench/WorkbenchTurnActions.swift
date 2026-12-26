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
    /// `-workbench.alwaysShowTurnActions YES`: the actions stay visible, for screenshots and UI checks
    /// (and for view tests, which cannot move a real pointer).
    static var alwaysVisible = UserDefaults.standard.bool(forKey: "workbench.alwaysShowTurnActions")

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
            TurnActionButton(systemImage: copied ? TurnActionSymbol.done : TurnActionSymbol.copy,
                             title: copied ? Text("Copied") : Text("Copy")) {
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
                TurnActionButton(systemImage: TurnActionSymbol.fork, title: Text("Fork from here"),
                                 detail: Text("Starts a new session from this point. This one stays as it is.")) {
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
            TurnActionButton(systemImage: isSpeaking ? TurnActionSymbol.stopReading : TurnActionSymbol.readAloud,
                             title: isSpeaking ? Text("Stop reading") : Text("Read aloud")) {
                speaker.toggle(key, text: answerText)
            }
            if isMain, center.supports(LocalMethod.sessionsSide) {
                TurnActionButton(systemImage: TurnActionSymbol.sideChat, title: Text("Ask in side chat"),
                                 detail: Text("Asks a quick question on the side. This conversation is not interrupted.")) {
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
        .environment(\.actionTooltipsActive, visible)
        .opacity(visible ? 1 : 0)
        .animation(.easeOut(duration: 0.12), value: visible)
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hover.set(endSeq, inside: $0) }
    }

    private var answerText: String {
        LocalProposedPlan.plain(LocalTurnAnswer.text(endingAt: endSeq, in: store.transcriptItems(for: sessionId)))
    }
}

/// The symbols of the action buttons: thin outline SF Symbols at regular weight, as close to the
/// Claude app's set as SF Symbols get. All exist on macOS 14.
enum TurnActionSymbol {
    static let copy = "square.on.square"
    static let done = "checkmark"
    static let fork = "arrow.branch"
    static let rewind = "arrow.counterclockwise"
    static let edit = "pencil"
    static let readAloud = "speaker.wave.2"
    static let stopReading = "stop.circle"
    static let sideChat = "bubble.left.and.bubble.right"
    static let cancel = "xmark"
}

/// One of the user's messages with its actions, shown while the pointer is over it: when it was
/// sent, fork from here, rewind, edit and copy. Fork, rewind and edit wait for the agent to finish.
///
/// Rewind takes the conversation, the files the agent changed, or both back to just before the
/// message (`RewindSheet` asks which) and puts the message into the message field. Edit turns the
/// bubble into a field; saving rewinds the same way and sends the edited text as the newest message, with the message's attachments and the
/// mentions still named in the text.
struct UserMessageRow<Bubble: View>: View {
    let store: LocalAgentStore
    let sessionId: LocalSessionID
    let item: LocalTranscriptItem
    let text: String
    @ViewBuilder let bubble: () -> Bubble

    @State private var hovered = false
    @State private var copied = false
    @State private var busy = false
    /// What the open confirmation offers; nil while none is open.
    @State private var confirming: RewindOptions?
    @State private var editing = false
    @State private var draft = ""
    @State private var editError: String?
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if editing {
                editor
            } else {
                bubble()
                let visible = hovered || busy || confirming != nil || TurnHoverState.alwaysVisible
                actions
                    .environment(\.actionTooltipsActive, visible)
                    .opacity(visible ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: visible)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        // The line of actions takes room only under the pointer's message, not between rows.
        .padding(.bottom, editing ? 0 : -10)
        .sheet(item: $confirming) { options in
            RewindSheet(options: options, folder: store.session(sessionId)?.cwd) { scope in
                confirming = nil
                switch options.purpose {
                case .rewind: rewind(scope)
                case .edit: sendEdit(scope)
                }
            } onCancel: {
                confirming = nil
            }
        }
    }

    /// Whether this daemon and session offer rewinding (and so in-place editing).
    private var canRewind: Bool {
        let session = store.session(sessionId)
        let isMain = session.map { $0.parentId == nil && !$0.isSide } ?? false
        return isMain && ComposerCenter.shared.supports(LocalMethod.sessionsRewind) && item.seq > 0
    }

    @ViewBuilder
    private var actions: some View {
        let session = store.session(sessionId)
        let isMain = session.map { $0.parentId == nil && !$0.isSide } ?? false
        let working = store.isWorking(sessionId)
        let center = ComposerCenter.shared
        let canFork = isMain && center.supports(LocalMethod.sessionsFork)
        let connected = store.connection.isConnected
        HStack(spacing: 2) {
            Text(Date(timeIntervalSince1970: TimeInterval(item.at) / 1000), format: .relative(presentation: .named))
                .font(WorkbenchTheme.Fonts.caption)
                .foregroundStyle(WorkbenchTheme.tertiaryText)
                .padding(.trailing, 6)
            if canFork {
                let endSeq = LocalTurnAnswer.endSeq(afterMessage: item.seq, in: store.transcriptItems(for: sessionId))
                TurnActionButton(systemImage: TurnActionSymbol.fork, title: Text("Fork from here"),
                                 detail: endSeq == nil
                                     ? Text("Fork is unavailable while the agent is working")
                                     : Text("Starts a new session from this point. This one stays as it is.")) {
                    fork(through: endSeq)
                }
                .disabled(endSeq == nil || busy)
            }
            if canRewind {
                TurnActionButton(systemImage: TurnActionSymbol.rewind, title: Text("Rewind"),
                                 detail: working
                                     ? Text("Rewind is unavailable while the agent is working")
                                     : restoresFiles
                                     ? Text("Goes back to before this message. You choose what goes back first.")
                                     : Text("Goes back to before this message and puts it in the message field. Files stay as they are.")) {
                    confirmRewind()
                }
                .disabled(working || busy || !connected)
                TurnActionButton(systemImage: TurnActionSymbol.edit, title: Text("Edit"),
                                 detail: working
                                     ? Text("Edit is unavailable while the agent is working")
                                     : Text("Saving sends this as your latest message and restarts from here.")) {
                    startEditing()
                }
                .disabled(working || busy || !connected)
            }
            TurnActionButton(systemImage: copied ? TurnActionSymbol.done : TurnActionSymbol.copy,
                             title: copied ? Text("Copied") : Text("Copy")) {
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

    // MARK: Editing in place

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let extras = item.extras, !extras.isEmpty {
                MessageExtrasView(extras: extras)
            }
            TextEditor(text: $draft)
                .font(WorkbenchTheme.Fonts.body)
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .frame(minHeight: 40, maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WorkbenchTheme.fill))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(editorFocused ? 0.7 : 0.35), lineWidth: 1))
                .onKeyPress(.escape) {
                    cancelEditing()
                    return .handled
                }
                // The field takes Return itself; ⌘Return saves (as the Save button's shortcut says).
                .onKeyPress(keys: [.return]) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    saveEdit()
                    return .handled
                }
                .accessibilityLabel(Text("Edit message"))
            if let editError {
                Text(verbatim: editError)
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 8) {
                (restoresFiles
                    ? Text("Saving sends this as your latest message and restarts from here. If the agent changed files, you choose first whether they go back too.")
                    : Text("Saving sends this as your latest message and restarts from here. Files the agent changed stay as they are."))
                    .font(WorkbenchTheme.Fonts.caption)
                    .foregroundStyle(WorkbenchTheme.tertiaryText)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Cancel") { cancelEditing() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
                Button("Save") { saveEdit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (item.extras?.attachments.isEmpty ?? true)
                              || store.isWorking(sessionId) || !store.connection.isConnected)
            }
        }
        .padding(.leading, 60)
    }

    private func startEditing() {
        ActionTooltipCenter.shared.dismiss()
        draft = text
        editError = nil
        editing = true
        Task {
            try? await Task.sleep(for: .milliseconds(30))
            editorFocused = true
        }
    }

    private func cancelEditing() {
        editing = false
        editError = nil
    }

    /// Saves the edit: when files can go back too, the user is asked first what goes back;
    /// otherwise the conversation goes back at once.
    private func saveEdit() {
        guard !busy, canRewind, !store.isWorking(sessionId), store.connection.isConnected else { return }
        guard !editedText.isEmpty || !(item.extras?.attachments ?? []).isEmpty else { return }
        guard restoresFiles else { return sendEdit(.conversation) }
        busy = true
        editError = nil
        Task {
            let files = await checkFiles()
            busy = false
            guard editing else { return }
            switch files {
            case .known(let report) where report.files.isEmpty && report.skipped.isEmpty: sendEdit(.conversation)
            case .unsupported: sendEdit(.conversation)
            case let files: confirming = RewindOptions(purpose: .edit, files: files)
            }
        }
    }

    private var editedText: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Rewinds to before the message, then sends the edited text as the newest message. If the
    /// send fails after the rewind, the text goes to the message field so nothing is lost.
    private func sendEdit(_ scope: LocalRewindScope) {
        guard !busy, canRewind, !store.isWorking(sessionId), store.connection.isConnected else { return }
        let edited = editedText
        let attachments = item.extras?.attachments ?? []
        // A mention travels with the message only while its `@label` is still in the text.
        let mentions = (item.extras?.mentions ?? []).filter { edited.contains("@" + $0.label) }
        busy = true
        let center = ComposerCenter.shared
        Task {
            defer { busy = false }
            let report: LocalFileRestoreReport?
            do {
                report = try await store.rewindSession(sessionId, throughSeq: item.seq - 1, scope: scope)
            } catch {
                if center.noteFailure(error, method: LocalMethod.sessionsRewind) { editing = false }
                editError = LocalAgentStore.message(for: error)
                return
            }
            editing = false
            noteIgnoredFiles(scope, report)
            do {
                try await store.sendMessage(edited, attachments: attachments, mentions: mentions, to: sessionId)
            } catch {
                let composer = center.state(for: sessionId, store: store)
                composer.restoreCancelled(LocalInboxEntry(id: "", text: edited, attachments: attachments, mentions: mentions))
                composer.error = LocalAgentStore.message(for: error)
            }
        }
    }

    // MARK: Rewind and fork

    /// Whether this daemon may restore files; false once it said it does not know the preview.
    private var restoresFiles: Bool { ComposerCenter.shared.supports(LocalMethod.sessionsRewindPreview) }

    /// Asks the daemon what going back to before this message would do to files.
    private func checkFiles() async -> RewindOptions.Files {
        guard restoresFiles else { return .unsupported }
        do {
            return .known(try await store.previewRewind(sessionId, throughSeq: item.seq - 1).files)
        } catch {
            if ComposerCenter.shared.noteFailure(error, method: LocalMethod.sessionsRewindPreview) { return .unsupported }
            return .failed(LocalAgentStore.message(for: error))
        }
    }

    /// Opens the confirmation at once and fills in the files when the daemon has checked them.
    private func confirmRewind() {
        confirming = RewindOptions(purpose: .rewind, files: restoresFiles ? .checking : .unsupported)
        guard restoresFiles else { return }
        Task {
            let files = await checkFiles()
            if confirming?.files == .checking { confirming?.files = files }
        }
    }

    /// A daemon that ignored the request for files rewound the conversation only: say so.
    private func noteIgnoredFiles(_ scope: LocalRewindScope, _ report: LocalFileRestoreReport?) {
        guard scope.includesFiles, report == nil else { return }
        ComposerCenter.shared.state(for: sessionId, store: store).error =
            String(localized: "Only the conversation went back. This version of the local agent cannot restore files.")
    }

    private func rewind(_ scope: LocalRewindScope) {
        guard !busy, canRewind, store.connection.isConnected else { return }
        busy = true
        let center = ComposerCenter.shared
        let composer = center.state(for: sessionId, store: store)
        let extras = item.extras
        Task {
            defer { busy = false }
            do {
                let report = try await store.rewindSession(sessionId, throughSeq: item.seq - 1, scope: scope)
                if scope.includesConversation {
                    // Before any draft the user has started, as "Cancel and edit" does.
                    composer.restoreCancelled(LocalInboxEntry(id: "", text: text, attachments: extras?.attachments ?? [],
                                                              mentions: extras?.mentions ?? []))
                }
                noteIgnoredFiles(scope, report)
            } catch {
                center.noteFailure(error, method: LocalMethod.sessionsRewind)
                composer.error = LocalAgentStore.message(for: error)
            }
        }
    }

    private func fork(through seq: UInt64?) {
        guard let seq, !busy, store.connection.isConnected else { return }
        busy = true
        let center = ComposerCenter.shared
        Task {
            defer { busy = false }
            do {
                try await store.forkSession(sessionId, throughSeq: seq)
            } catch {
                center.noteFailure(error, method: LocalMethod.sessionsFork)
                center.state(for: sessionId, store: store).error = error.localizedDescription
            }
        }
    }
}

/// A small icon button of an action bar, with a quick caption (`actionTooltip`) instead of the
/// slow system tooltip. VoiceOver reads the title as its label and the description as its hint.
struct TurnActionButton: View {
    let systemImage: String
    let title: Text
    var detail: Text?
    let perform: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button {
            ActionTooltipCenter.shared.dismiss()
            perform()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(TurnActionButtonStyle())
        .actionTooltip(title, detail: detail)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? Text(verbatim: ""))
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
