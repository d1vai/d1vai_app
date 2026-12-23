#if os(macOS)
import AppKit
import OSLog

/// Hold the talk key, say what you want, let go: voice control of the Mac.
///
/// The path of a sentence, fastest first:
/// 1. Speech is recognized on this Mac while the key is held.
/// 2. `VoiceCommandRouter` recognizes commands exactly (open an app, a shortcut, scroll, click a
///    named control, type, search, volume…) and `VoiceActionExecutor` runs them at once. No
///    model is asked; from key up to done is the recognizer's settling time plus milliseconds.
/// 3. Only what is not a command goes to an agent session with the computer-use tools.
///
/// Things that cannot be undone (quitting an app, a button called Delete or Send) wait for a tap
/// of the talk key; pressing Esc twice stops the agent.
@MainActor
@Observable
final class VoiceControlCenter {
    static let shared = VoiceControlCenter()

    /// How the last sentence went, for Settings.
    struct Report: Equatable {
        var transcript: String
        var outcome: String
        /// "On this Mac" or "Agent".
        var route: String
        /// Key up to done (local) or to handed over (agent).
        var milliseconds: Int
    }

    private(set) var lastReport: Report?
    private(set) var isEnabled = false
    private(set) var appCount = 0

    @ObservationIgnored private weak var environment: AppEnvironment?
    @ObservationIgnored private let monitor = VoiceHotkeyMonitor()
    @ObservationIgnored private let speech = VoiceSpeechRecognizer()
    @ObservationIgnored private let executor = VoiceActionExecutor()
    @ObservationIgnored private let hud = VoiceHUDController()
    @ObservationIgnored private let log = Logger(subsystem: "ai.d1v.d1vaiapp", category: "voice")

    @ObservationIgnored private var index = VoiceAppIndex()
    @ObservationIgnored private var indexBuiltAt: ContinuousClock.Instant?
    @ObservationIgnored private var hints: [String] = []
    @ObservationIgnored private var showTask: Task<Void, Never>?
    @ObservationIgnored private var pending: (steps: [VoiceStep], transcript: String, expires: Task<Void, Never>)?
    @ObservationIgnored private var agentSessionId: LocalSessionID?
    @ObservationIgnored private var agentUsedAt: ContinuousClock.Instant?
    @ObservationIgnored private var agentWatch: Task<Void, Never>?
    @ObservationIgnored private var hotkey = VoiceHotkey.fn
    @ObservationIgnored private var languages = ["en-US"]
    @ObservationIgnored private var languageTask: Task<Void, Never>?
    @ObservationIgnored private var listeningContext: VoiceContext?
    @ObservationIgnored private var launchObserver: NSObjectProtocol?
    @ObservationIgnored private var mode = VoiceMode.dictation
    @ObservationIgnored private var caption = VoiceCaption()
    @ObservationIgnored private var continuousTask: Task<Void, Never>?
    @ObservationIgnored private var askedForAccess = false
    @ObservationIgnored private var didRehearse = false
    @ObservationIgnored private var isUnsure = false
    /// Whether the app has finished launching (true at once in tests, which have no launch).
    @ObservationIgnored private var hasLaunched = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Launched with `-local.voice.rehearsal YES`, commands are heard and routed but nothing is
    /// done: for measuring recognition on a Mac in use, where a real "close tab" would land in
    /// whatever is in front.
    private static let isRehearsal = UserDefaults.standard.bool(forKey: "local.voice.rehearsal")

    private init() {
        monitor.onOutput = { [weak self] output in self?.handle(output) }
        monitor.onDoubleEscape = { [weak self] in self?.stopAgent(announce: true) }
        // A click on the pill closes whatever it shows. Read from the mouse monitor: the click
        // itself does not reliably reach a window of an app that is not in front.
        monitor.onMouseDown = { [weak self] point in
            guard let self, self.hud.model.isClosable, self.hud.contains(point) else { return }
            self.closePill()
        }
        monitor.currentHotkey = {
            VoiceHotkey(rawValue: UserDefaults.standard.string(forKey: SystemIntegrationSettings.voiceHotkey) ?? "fn") ?? .fn
        }
        monitor.onHotkeyChanged = { [weak self] fresh in
            self?.hotkey = fresh
            self?.hud.model.hotkey = fresh.symbol
        }
        monitor.onEscape = { [weak self] in
            guard let self, self.isContinuous else { return }
            self.stopContinuous()
        }
        speech.onPartial = { [weak self] heard in
            guard let self else { return }
            let context = self.listeningContext ?? self.context()
            let pick = VoiceLanguageChoice.pick(heard) { text in
                if case .local = VoiceCommandRouter.route(text, context: context) { return true }
                return false
            }
            guard let pick else { return }
            self.caption.feed(pick.text)
            self.hud.update(transcript: self.caption.text, draft: self.caption.draft)
        }
        speech.onLevel = { [weak self] level in self?.hud.model.level = level }
    }

    func attach(_ environment: AppEnvironment) {
        self.environment = environment
        settingsChanged()
        // This runs from the app's initializer, before AppKit is up. Event monitors wait for the
        // launch to finish: one for the app's own events added that early never fires, and one
        // for other apps' events added that early kept the main window from coming on screen.
        if launchObserver == nil {
            launchObserver = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.hasLaunched = true
                    self?.settingsChanged()
                    self?.rehearseFolderIfAsked()
                    self?.rehearseDictationIfAsked()
                }
            }
        }
    }

    /// Launched with `-local.voice.rehearsalFolder <folder>`: every recording in the folder is
    /// heard and routed as a command would be, nothing is run, and `results.tsv` is written
    /// there. No microphone, speaker or key is involved, so it measures recognition and routing
    /// on a Mac in use without disturbing it or being disturbed.
    private func rehearseFolderIfAsked() {
        guard let folder = UserDefaults.standard.string(forKey: "local.voice.rehearsalFolder"), !didRehearse else { return }
        didRehearse = true
        Task {
            guard await VoiceSpeechRecognizer.requestAccess() else { return }
            let directory = URL(fileURLWithPath: folder)
            let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["aiff", "wav", "m4a", "caf"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            var lines = ["file\tpill\tsame\tpicked\troute\texpected\tms\theard"]
            let context = context()
            let isCommand: (String) -> Bool = { text in
                if case .local = VoiceCommandRouter.route(text, context: context) { return true }
                return false
            }
            for file in files {
                let start = ContinuousClock.now
                var candidates: [VoiceHeard] = []
                for language in languages {
                    // As live: the next language hears it only when the first leaves a doubt.
                    if !candidates.isEmpty, !VoiceLanguageChoice.needsSecondOpinion(candidates, isCommand: isCommand) { break }
                    if let heard = await speech.hear(file: file, language: language, hints: hints) { candidates.append(heard) }
                }
                let picked = VoiceLanguageChoice.pick(candidates, isCommand: isCommand)
                var route = "nothing heard"
                if let picked {
                    switch VoiceCommandRouter.route(picked.text, context: context) {
                    case .local(let steps): route = VoiceLanguageChoice.isTooDoubtfulToRun(picked) ? "not a command" : steps.map { String(describing: $0) }.joined(separator: ", ")
                    case .agent: route = VoiceCommandRouter.isRequest(picked.text) && picked.confidence >= 0.3 ? "agent" : "not a command"
                    case .empty: route = "nothing heard"
                    }
                }
                // A file named "<n>__<voice>__<sentence>" says what was meant.
                var expected = ""
                if let meant = file.deletingPathExtension().lastPathComponent.components(separatedBy: "__").last, file.lastPathComponent.contains("__") {
                    switch VoiceCommandRouter.route(meant, context: context) {
                    case .local(let steps): expected = steps.map { String(describing: $0) }.joined(separator: ", ")
                    case .agent: expected = "agent"
                    case .empty: expected = "nothing heard"
                    }
                }
                let heard = candidates.map { "\($0.language) “\($0.text)” \(String(format: "%.2f", $0.confidence))" }.joined(separator: " | ")
                let shown = picked.map { route != "not a command" && route != "agent" && VoiceLanguageChoice.isUnsure($0) } ?? false
                lines.append("\(file.lastPathComponent)\t\(shown ? "shown" : "silent")\t\(expected.isEmpty ? "" : (expected == route ? "yes" : "NO"))\t\(picked?.text ?? "")\t\(route)\t\(expected)\t\(Self.milliseconds(start, .now))\t\(heard)")
            }
            try? lines.joined(separator: "\n").write(to: directory.appendingPathComponent("results.tsv"), atomically: true, encoding: .utf8)
            log.info("voice: rehearsed \(files.count) recordings")
        }
    }

    /// Launched with `-local.voice.rehearsalDictation <recording>`: the recording is dictated
    /// through the live path (partial results, caption pill, joining across pauses) without
    /// microphone, sound or pasting, and what would be typed is written next to it as
    /// `<recording>.dictated.txt`, with every partial result in `<recording>.partials.txt`.
    private func rehearseDictationIfAsked() {
        guard let path = UserDefaults.standard.string(forKey: "local.voice.rehearsalDictation"), !didRehearse else { return }
        didRehearse = true
        Task {
            guard await VoiceSpeechRecognizer.requestAccess() else { return }
            await speech.prepare(languages: languages)
            let file = URL(fileURLWithPath: path)
            var partials: [String] = []
            var raw: [String] = []
            caption.reset()
            hud.model.mode = .dictation
            hud.show(.listening, transcript: "")
            let showing = speech.onPartial
            speech.onPartial = { [weak self] heard in
                showing?(heard)
                if let text = heard.first?.text { partials.append(text) }
                _ = self
            }
            speech.onRawPartial = { raw.append($0) }
            do {
                mode = .dictation
                try speech.start(languages: languages, hints: [], dictation: true, file: file)
                checkLanguageSoon()
            } catch {
                try? "failed: \(error)".write(to: file.appendingPathExtension("dictated.txt"), atomically: true, encoding: .utf8)
                return
            }
            await speech.waitForFile()
            let picked = await hear { _ in false }
            speech.onPartial = showing
            speech.onRawPartial = nil
            let text = (picked?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            hud.show(.done, transcript: text, message: "", hideAfter: .seconds(3))
            try? (["raw:"] + raw + ["", "joined:"] + partials).joined(separator: "\n").write(to: file.appendingPathExtension("partials.txt"), atomically: true, encoding: .utf8)
            try? text.write(to: file.appendingPathExtension("dictated.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// Applies the settings: the monitor runs only while voice control is on.
    func settingsChanged() {
        let enabled = LocalWorkbench.isAvailable && SystemIntegrationSettings.bool(SystemIntegrationSettings.voiceControl)
        let defaults = UserDefaults.standard
        hotkey = VoiceHotkey(rawValue: defaults.string(forKey: SystemIntegrationSettings.voiceHotkey) ?? "fn") ?? .fn
        languages = VoiceSpeechRecognizer.resolvedLanguages(setting: defaults.string(forKey: SystemIntegrationSettings.voiceLanguage))
        // The language understood last time listens first, also after a restart.
        if let last = defaults.string(forKey: Self.lastLanguageKey), let index = languages.firstIndex(of: last), index > 0 {
            languages.swapAt(0, index)
        }
        hud.model.hotkey = hotkey.symbol
        isEnabled = enabled
        if enabled {
            // Not before the app has launched: see `attach`.
            if hasLaunched { monitor.start(hotkey: hotkey) }
            rebuildIndex()
            if VoiceSpeechRecognizer.speechStatus == .authorized { languages.forEach { speech.warmUp(language: $0) } }
        } else {
            stopContinuous(quietly: true)
            monitor.stop()
            speech.cancel()
            hud.hide()
        }
    }

    var resolvedLanguages: [String] { languages }
    var recognizesOnDevice: Bool { languages.allSatisfy { speech.isOnDevice($0) } }

    // MARK: Apps

    private func rebuildIndex() {
        indexBuiltAt = .now
        Task.detached(priority: .utility) {
            let index = VoiceAppIndex.scan()
            await MainActor.run {
                self.index = index
                self.appCount = index.count
                // Names the recognizer should expect: apps, sites and the command words.
                self.hints = Array((index.displayNames + VoiceSites.all.flatMap(\.names) + Self.vocabulary).prefix(400))
            }
        }
    }

    private static let vocabulary = ["打开", "关闭", "标签页", "新建标签页", "刷新", "全屏", "最小化", "向下滚动", "向上滚动", "音量", "静音", "截图", "锁屏",
                                     "点击", "输入", "搜索", "撤销", "粘贴", "复制", "全选", "回车", "new tab", "close tab", "scroll down", "scroll up",
                                     "full screen", "volume up", "volume down", "mute", "screenshot"]

    private func context() -> VoiceContext {
        let index = self.index
        var browser: VoiceApp?
        if let url = URL(string: "https://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: url) {
            browser = VoiceApp(name: FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""),
                               bundleId: Bundle(url: app)?.bundleIdentifier, path: app.path)
        }
        return VoiceContext(frontBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, agentRunning: agentIsRunning) { spoken in
            let name = VoiceAppIndex.normal(spoken)
            if ["浏览器", "默认浏览器", "browser", "webbrowser", "defaultbrowser"].contains(name), let browser { return browser }
            return index.find(spoken)
        }
    }

    /// ✕ on the pill: stop listening, drop the question, or stop the agent.
    private func closePill() {
        if isContinuous {
            stopContinuous()
        } else if speech.isListening {
            // As if another key had been pressed: the release that follows does nothing.
            monitor.cancelHold()
            cancelListening()
            hud.hide()
        } else if pending != nil {
            dropPending()
            hud.hide()
        } else if hud.model.phase == .working {
            stopAgent(announce: true)
        }
    }

    // MARK: The key

    private func handle(_ output: VoiceHoldRecognizer.Output) {
        switch output {
        case .begin(let mode):
            // Hands-free mode is already listening.
            guard !isContinuous else { return }
            self.mode = mode
            hud.model.mode = mode == .dictation ? .dictation : .control
            begin()
        case .cancel:
            guard !isContinuous else { return }
            cancelListening()
        case .tap:
            if !isContinuous { cancelListening() }
            confirmPending()
        case .tripleTap:
            if isContinuous {
                stopContinuous()
            } else {
                cancelListening()
                startContinuous()
            }
        case .end:
            guard !isContinuous else { return }
            Task { await end() }
        }
    }

    /// Asks for the microphone and speech recognition the first time; false until both are allowed.
    private func ensureAccess() -> Bool {
        if VoiceSpeechRecognizer.isAuthorized { return true }
        // The first press asks; the user talks on the next one. After a refusal, say why
        // nothing is heard (once the press is clearly a hold).
        guard !askedForAccess else {
            showTask?.cancel()
            showTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(280))
                guard !Task.isCancelled, let self else { return }
                self.log.info("voice: hold without microphone or speech permission")
                self.hud.show(.failed, transcript: "", message: String(localized: "Voice control needs the microphone and speech recognition"), hideAfter: .seconds(3))
            }
            return false
        }
        askedForAccess = true
        log.info("voice: asking for microphone and speech permission")
        Task {
            if await VoiceSpeechRecognizer.requestAccess() {
                languages.forEach { speech.warmUp(language: $0) }
            } else {
                hud.show(.failed, transcript: "", message: String(localized: "Voice control needs the microphone and speech recognition"), hideAfter: .seconds(4))
            }
        }
        return false
    }

    private func begin() {
        guard ensureAccess() else { return }
        do {
            listeningContext = context()
            caption.reset()
            try speech.start(languages: languages, hints: hints, dictation: mode == .dictation)
        } catch {
            log.error("voice: could not start listening: \(String(describing: error))")
            hud.show(.failed, transcript: "", message: String(localized: "Could not start listening"), hideAfter: .seconds(3))
            return
        }
        log.info("voice: listening \(self.mode.rawValue, privacy: .public) (\(self.languages.joined(separator: ","), privacy: .public))")
        checkLanguageSoon()
        // The pill appears once the press is clearly a hold, so a tap never flashes it.
        showTask?.cancel()
        showTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, let self, self.speech.isListening else { return }
            self.dropPending()
            self.hud.show(.listening, transcript: "")
        }
    }

    private func cancelListening() {
        showTask?.cancel()
        guard speech.isListening else { return }
        speech.cancel()
        if hud.model.phase == .listening { hud.hide() }
    }

    private func end() async {
        showTask?.cancel()
        guard speech.isListening else { return }
        let released = ContinuousClock.now
        if mode == .dictation {
            await finishDictation(released: released)
        } else {
            await finishCommand(released: released, continuous: false)
        }
        // Apps installed since the index was built.
        if let built = indexBuiltAt, ContinuousClock.now - built > .seconds(600) { rebuildIndex() }
    }

    static let lastLanguageKey = "local.voice.lastLanguage"

    /// Notes an event in the history kept on this Mac (see `VoiceHistory`).
    private func note(_ kind: String, _ fields: String...) {
        guard let history = Self.history else { return }
        let arguments = ProcessInfo.processInfo.arguments
        let source = arguments.contains { $0.hasPrefix("-local.voice.rehearsal") } ? "test" : "mic"
        let line = VoiceHistory.line(at: Date(), source: source, kind: kind, fields: fields)
        Task.detached(priority: .utility) { history.add(line) }
    }

    private static let history = VoiceHistory.standard

    /// A dictation is listened to in one language, and the wrong one writes nonsense for as
    /// long as the user talks. Two seconds in, the English recognizer hears the start once
    /// more: it is sure of English and doubts anything else, so that tells the language. If
    /// the other one should be listening, it takes over and hears the sentence from its start.
    private func checkLanguageSoon() {
        languageTask?.cancel()
        guard mode == .dictation, languages.count > 1, let english = languages.first(where: { $0.hasPrefix("en") }) else { return }
        languageTask = Task { [weak self] in
            for wait in [1_800, 1_800] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, !Task.isCancelled, self.speech.isListening, self.mode == .dictation else { return }
                let heard = await self.speech.again(language: english, limit: .milliseconds(1_200))
                guard !Task.isCancelled, self.speech.isListening else { return }
                guard let spoken = VoiceLanguageChoice.spoken(english: heard, languages: self.languages) else { continue }
                self.note("language", "\(english) “\(heard?.text ?? "")” \(String(format: "%.2f", heard?.confidence ?? 0))", spoken)
                self.log.info("voice: language check \(english, privacy: .public) “\(heard?.text ?? "", privacy: .public)” \(String(format: "%.2f", heard?.confidence ?? 0), privacy: .public) → \(spoken, privacy: .public)")
                // Also when the language was right: hearing the start again in the language
                // that is listening ends its live sentence, so it is taken up afresh.
                let changes = spoken != self.speech.liveLanguage
                // The newer model is not disturbed by the check; it goes on when it was right.
                if !changes, self.speech.settlesItself { return }
                if self.speech.relisten(in: spoken), changes {
                    self.caption.reset()
                    if let index = self.languages.firstIndex(of: spoken), index > 0 { self.languages.swapAt(0, index) }
                }
                return
            }
        }
    }

    /// Closes the microphone and settles on what was said: the language that listened, or,
    /// when it found no command or doubts its words, the other one hearing the same audio.
    private func hear(isCommand: @escaping (String) -> Bool) async -> VoiceHeard? {
        languageTask?.cancel()
        var candidates = await speech.finish { heard in heard.contains { isCommand($0.text) } }
        // A long dictation is not heard again in the other language: the replay is cut off
        // after a moment and would only offer the beginning.
        let isLong = (candidates.first?.text.count ?? 0) >= 15
        if !isLong, VoiceLanguageChoice.needsSecondOpinion(candidates, isCommand: isCommand), speech.peakLevel > 0.15 {
            for language in languages where !candidates.contains(where: { $0.language == language }) {
                if let second = await speech.again(language: language) { candidates.append(second) }
            }
        }
        let picked = VoiceLanguageChoice.pick(candidates, isCommand: isCommand)
        // Whoever was understood listens first next time.
        if let picked, let index = languages.firstIndex(of: picked.language), index > 0 {
            languages.swapAt(0, index)
        }
        if let first = languages.first { UserDefaults.standard.set(first, forKey: Self.lastLanguageKey) }
        note("heard", mode.rawValue, candidates.map { "\($0.language) “\($0.text)” \(String(format: "%.2f", $0.confidence))" }.joined(separator: " | "),
             picked?.language ?? "-", String(format: "level %.2f", speech.peakLevel), speech.errors.joined(separator: "; "))
        log.info("voice: heard \(candidates.map { "\($0.language) “\($0.text)” \(String(format: "%.2f", $0.confidence))" }.joined(separator: " | "), privacy: .public)")
        log.info("voice: level \(String(format: "%.2f", self.speech.peakLevel), privacy: .public) on device \(self.recognizesOnDevice, privacy: .public) errors \(self.speech.errors.joined(separator: "; "), privacy: .public)")
        return picked
    }

    // MARK: Dictation

    /// Pastes what was said where the cursor is. Without Accessibility it cannot press ⌘V in
    /// another app, so the words stay on the clipboard for the user to paste.
    private func finishDictation(released: ContinuousClock.Instant) async {
        let picked = await hear { _ in false }
        isUnsure = false
        let text = (picked?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            hud.show(.failed, transcript: "", message: String(localized: "Didn’t catch that"), hideAfter: .milliseconds(1_200))
            return
        }
        guard VoiceActionExecutor.accessibilityAllowed() else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            report(text, outcome: String(localized: "Copied. Press ⌘V to paste, or allow Accessibility so D1V can type"), route: "Dictation", since: released)
            return
        }
        do {
            try await executor.paste(text, waitsForClipboard: false)
            report(text, outcome: String(localized: "Pasted"), route: "Dictation", since: released)
        } catch let failure as VoiceActionExecutor.Failure {
            report(text, outcome: failure.message, route: "Dictation", since: released, failed: true)
        } catch {
            report(text, outcome: error.localizedDescription, route: "Dictation", since: released, failed: true)
        }
    }

    // MARK: Commands

    private func finishCommand(released: ContinuousClock.Instant, continuous: Bool) async {
        let context = listeningContext ?? context()
        let isCommand: (String) -> Bool = { text in
            if case .local = VoiceCommandRouter.route(text, context: context) { return true }
            return false
        }
        let picked = await hear(isCommand: isCommand)
        let transcript = picked?.text ?? ""
        let heard = ContinuousClock.now
        // A spoken yes or no to what is waiting.
        if pending != nil, let yes = VoiceCommandRouter.answer(transcript) {
            if yes {
                confirmPending()
            } else {
                dropPending()
                hud.show(.done, transcript: "", message: String(localized: "Cancelled"), hideAfter: .milliseconds(1_200))
            }
            return
        }
        if continuous, VoiceCommandRouter.isStopListening(transcript) {
            stopContinuous()
            return
        }
        // English hearings come with a usable confidence (Chinese ones are near zero even when
        // right): below this the command still runs, but the pill says what was done.
        isUnsure = picked.map(VoiceLanguageChoice.isUnsure) ?? false
        if await schedule(transcript, released: released) { return }
        switch VoiceCommandRouter.route(transcript, context: context) {
        case .empty:
            if !continuous { hud.show(.failed, transcript: "", message: String(localized: "Didn’t catch that"), hideAfter: .milliseconds(1_200)) }
        case .local(let steps):
            if let picked, VoiceLanguageChoice.isTooDoubtfulToRun(picked) {
                report(transcript, outcome: String(localized: "Didn’t catch that"), route: "On this Mac", since: released, failed: true)
            } else {
                await run(steps, transcript: transcript, released: released, heard: heard)
            }
        case .agent(let request):
            // Words the recognizer itself doubts are noise or a misheard command: a model would
            // only guess. Hands-free mode hears the room too, so it asks for more certainty.
            let confidence = picked?.confidence ?? 0
            if confidence > 0, confidence < (continuous ? 0.6 : 0.3) {
                report(request, outcome: String(localized: "Didn’t catch that"), route: "On this Mac", since: released, failed: true)
            } else {
                await ask(request, released: released)
            }
        }
    }

    // MARK: Scheduled tasks

    /// Runs a scheduled task by name, or opens the form for a new one. False for anything else.
    private func schedule(_ transcript: String, released: ContinuousClock.Instant) async -> Bool {
        guard let store = environment?.localAgent, store.schedules.isSupported,
              let command = VoiceScheduleCommand.match(transcript, names: store.schedules.all.map { ($0.id, $0.name) })
        else { return false }
        if Self.isRehearsal {
            report(transcript, outcome: String(describing: command), route: "Rehearsal", since: released)
            return true
        }
        switch command {
        case let .run(id, name):
            let started = await store.schedules.run(id)
            report(transcript, outcome: started ? String(localized: "Started “\(name)”") : store.schedules.error ?? "",
                   route: "On this Mac", since: released, failed: !started)
            if started {
                hud.show(.done, transcript: transcript, message: String(localized: "Started “\(name)”"), hideAfter: .milliseconds(1_800))
            }
        case let .draft(rule, prompt):
            store.schedules.draft = LocalScheduleSpec(prompt: prompt, rule: rule)
            SystemIntegrationCenter.shared.showBackgroundTasks()
            hud.show(.done, transcript: transcript, message: String(localized: "Choose its permissions, then save"), hideAfter: .milliseconds(2_400))
        }
        return true
    }

    // MARK: Hands-free

    var isContinuous: Bool { continuousTask != nil }

    /// Listens until turned off: each sentence is a command, run when the speaker pauses.
    private func startContinuous() {
        guard !isContinuous, ensureAccess() else { return }
        dropPending()
        mode = .control
        hud.model.mode = .continuous
        log.info("voice: hands-free on")
        continuousTask = Task { [weak self] in await self?.continuousLoop() }
    }

    func stopContinuous(quietly: Bool = false) {
        guard let task = continuousTask else { return }
        task.cancel()
        continuousTask = nil
        speech.cancel()
        hud.model.mode = .control
        log.info("voice: hands-free off")
        if quietly {
            hud.hide()
        } else {
            hud.show(.done, transcript: "", message: String(localized: "Voice control is off"), hideAfter: .milliseconds(1_500))
        }
    }

    private func continuousLoop() async {
        var quietSince = ContinuousClock.now
        while !Task.isCancelled {
            let context = context()
            listeningContext = context
            do {
                caption.reset()
                try speech.start(languages: languages, hints: hints, dictation: false)
            } catch {
                log.error("voice: could not start listening: \(String(describing: error))")
                stopContinuous(quietly: true)
                hud.show(.failed, transcript: "", message: String(localized: "Could not start listening"), hideAfter: .seconds(3))
                return
            }
            // A question that waits for "confirm" stays on screen.
            if pending == nil { hud.show(.listening, transcript: "") }
            // The sentence ends when the words stop changing: sooner when they already are a command.
            var words = ""
            var changed = ContinuousClock.now
            let opened = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                let now = ContinuousClock.now
                let text = speech.heard.first?.text ?? ""
                if text != words {
                    words = text
                    changed = now
                }
                if !words.isEmpty {
                    var complete = false
                    if case .local = VoiceCommandRouter.route(words, context: context) { complete = true }
                    if pending != nil, VoiceCommandRouter.answer(words) != nil { complete = true }
                    if now - changed > .milliseconds(complete ? 450 : 1_000) { break }
                } else if speech.hasEnded || now - opened > .seconds(45) {
                    break
                }
            }
            guard !Task.isCancelled else { return }
            if words.isEmpty {
                speech.cancel()
                if ContinuousClock.now - quietSince > .seconds(600) {
                    stopContinuous(quietly: true)
                    hud.show(.done, transcript: "", message: String(localized: "Voice control turned off after ten quiet minutes"), hideAfter: .seconds(3))
                    return
                }
                continue
            }
            quietSince = .now
            await finishCommand(released: .now, continuous: true)
            guard !Task.isCancelled else { return }
            // Leave the result up for a moment before listening again.
            try? await Task.sleep(for: .milliseconds(pending == nil ? 900 : 200))
        }
    }

    // MARK: Local commands

    private func run(_ steps: [VoiceStep], transcript: String, released: ContinuousClock.Instant, heard: ContinuousClock.Instant? = nil, confirmed: Bool = false) async {
        if Self.isRehearsal {
            report(transcript, outcome: "Would run: \(steps.map { String(describing: $0) }.joined(separator: ", "))", route: "Rehearsal", since: released)
            return
        }
        var last = ""
        for (offset, step) in steps.enumerated() {
            if let subject = VoiceSafety.confirmation(for: step), !(confirmed && offset == 0) {
                hold(Array(steps[offset...]), transcript: transcript, question: Self.question(for: step, subject: subject))
                return
            }
            if step == .stopAgent {
                stopAgent(announce: false)
                last = String(localized: "Stopped")
                continue
            }
            do {
                last = try await executor.run(step)
            } catch VoiceActionExecutor.Failure.notFound(let label) {
                // The window does not name it; an agent that can look may still find it.
                if SystemIntegrationSettings.bool(SystemIntegrationSettings.voiceAgent) {
                    await ask(transcript, released: released)
                } else {
                    report(transcript, outcome: VoiceActionExecutor.Failure.notFound(label).message, route: "On this Mac", since: released, failed: true)
                }
                return
            } catch let failure as VoiceActionExecutor.Failure {
                report(transcript, outcome: failure.message, route: "On this Mac", since: released, failed: true)
                return
            } catch {
                report(transcript, outcome: error.localizedDescription, route: "On this Mac", since: released, failed: true)
                return
            }
            if offset < steps.count - 1 { try? await Task.sleep(for: Self.pause(after: step)) }
        }
        if let heard {
            log.info("voice: recognized in \(Self.milliseconds(released, heard)) ms after key up, ran in \(Self.milliseconds(heard, .now)) ms")
        }
        report(transcript, outcome: last, route: "On this Mac", since: released, failed: false)
    }

    /// Time for the previous step to land before the next key goes out.
    private static func pause(after step: VoiceStep) -> Duration {
        switch step {
        case .openApp, .openURL: return .milliseconds(450)
        case .key, .click: return .milliseconds(160)
        default: return .milliseconds(80)
        }
    }

    private static func question(for step: VoiceStep, subject: String) -> String {
        switch step {
        case .quitApp, .key: return String(localized: "Quit \(subject)?")
        default: return String(localized: "Click “\(subject)”?")
        }
    }

    private func hold(_ steps: [VoiceStep], transcript: String, question: String) {
        dropPending()
        let expires = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.isContinuous == true ? 10 : 6))
            guard !Task.isCancelled, let self, self.pending != nil else { return }
            self.pending = nil
            if self.isContinuous {
                self.hud.show(.listening, transcript: "")
            } else {
                self.hud.hide()
            }
        }
        pending = (steps, transcript, expires)
        hud.show(.confirm, transcript: transcript, message: question)
    }

    private func dropPending() {
        pending?.expires.cancel()
        pending = nil
    }

    private func confirmPending() {
        guard let held = pending else { return }
        dropPending()
        Task { await run(held.steps, transcript: held.transcript, released: .now, confirmed: true) }
    }

    private func report(_ transcript: String, outcome: String, route: String, since: ContinuousClock.Instant, failed: Bool = false) {
        let elapsed = Self.milliseconds(since, .now)
        lastReport = Report(transcript: transcript, outcome: outcome, route: route, milliseconds: elapsed)
        note("result", route, outcome, "\(elapsed) ms", failed ? "failed" : "ok", transcript)
        log.info("voice: \(route, privacy: .public) \(elapsed) ms: \(outcome, privacy: .public)")
        // Done is done: the Mac shows the result itself, so the pill just leaves. It stays to say
        // what went wrong, and in a rehearsal, where nothing happens, to say what would have.
        if failed {
            hud.show(.failed, transcript: transcript, message: outcome, hideAfter: .milliseconds(2_600))
        } else if Self.isRehearsal || isUnsure {
            // Heard with a doubt ("new tab" can come back as "mute"): say what was done, so a
            // wrong guess is seen and not just felt.
            hud.show(.done, transcript: transcript, message: outcome, hideAfter: .milliseconds(1_400))
        } else if !isContinuous {
            hud.hide()
        }
    }

    private static func milliseconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int {
        let duration = to - from
        return Int(duration.components.seconds) * 1_000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }

    // MARK: The agent

    private var agentIsRunning: Bool {
        guard let id = agentSessionId, let state = environment?.localAgent.session(id)?.state else { return false }
        return state == .running || state == .waiting
    }

    /// Hands a sentence to the voice session (one session, reused while the talk goes on, so
    /// "再大一点" has something to refer to).
    private func ask(_ request: String, released: ContinuousClock.Instant) async {
        if Self.isRehearsal {
            report(request, outcome: "Would ask an agent", route: "Rehearsal", since: released)
            return
        }
        guard SystemIntegrationSettings.bool(SystemIntegrationSettings.voiceAgent), let store = environment?.localAgent else {
            report(request, outcome: String(localized: "Not a command I know"), route: "On this Mac", since: released, failed: true)
            return
        }
        guard VoiceCommandRouter.isRequest(request) else {
            report(request, outcome: String(localized: "Not a command I know"), route: "On this Mac", since: released, failed: true)
            return
        }
        hud.show(.working, transcript: request, message: request)
        guard await store.waitUntilConnected(launchDaemon: true, timeout: .seconds(10)) else {
            report(request, outcome: String(localized: "The local agent is not running"), route: "Agent", since: released, failed: true)
            return
        }
        // Every request goes to the one voice session (see `VoiceSession`).
        guard let sessionId = await openVoiceSession(store: store) else {
            report(request, outcome: String(localized: "Could not start a session"), route: "Agent", since: released, failed: true)
            return
        }
        agentSessionId = sessionId
        VoiceSession.storedId = sessionId
        agentUsedAt = .now
        let after = store.transcript(for: sessionId).items.last?.seq ?? 0
        store.send(Self.prompt(request), to: sessionId, delivery: .steer)
        lastReport = Report(transcript: request, outcome: String(localized: "Handed to the agent"), route: "Agent", milliseconds: Self.milliseconds(released, .now))
        log.info("voice: handed to the agent in \(Self.milliseconds(released, .now)) ms")
        watch(sessionId, request: request, after: after)
    }

    @ObservationIgnored private var creatingVoiceSession: Task<LocalSessionID?, Never>?

    /// The sidebar and hotkey share creation and the first-use decision.
    func openVoiceSession(store: LocalAgentStore) async -> LocalSessionID? {
        if let creatingVoiceSession { return await creatingVoiceSession.value }
        let task = Task<LocalSessionID?, Never> { @MainActor in
            guard await store.waitUntilConnected(launchDaemon: true, timeout: .seconds(10)) else { return nil }
            if let session = VoiceSession.current(in: store.sessions) {
                VoiceSession.storedId = session.id
                return session.id
            }
            let folder = Self.agentFolder(sessions: store.sessions, home: FileManager.default.homeDirectoryForCurrentUser)
            let preset = VoiceSession.initialPreset(memory: PermissionPresetMemory()) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "Allow Bypass Permissions?")
                alert.informativeText = String(localized: "Voice Control will edit files, run commands and use tools without asking first, with your access to this Mac. Only allow this in a trusted folder. You can change this mode in the voice session.") + "\n\n" + folder.path
                alert.addButton(withTitle: String(localized: "Ask")).keyEquivalent = "\r"
                alert.addButton(withTitle: String(localized: "Bypass Permissions")).hasDestructiveAction = true
                NSApp.activate(ignoringOtherApps: true)
                return alert.runModal() == .alertSecondButtonReturn
            }
            let id = await store.createQuietSession(in: folder, title: String(localized: "Voice Control"), preset: preset)
            if let id { VoiceSession.storedId = id }
            return id
        }
        creatingVoiceSession = task
        defer { creatingVoiceSession = nil }
        return await task.value
    }

    /// Where the voice session runs. The model comes from the folder (its environment or
    /// provider), so use the folder of the latest session that has one; the home folder often
    /// has none.
    static func agentFolder(sessions: [LocalSessionInfo], home: URL) -> URL {
        let usable = sessions
            .filter { !$0.model.isEmpty && $0.state != .archived && FileManager.default.fileExists(atPath: $0.cwd) }
            .max { $0.updatedAt < $1.updatedAt }
        return usable.map { URL(fileURLWithPath: $0.cwd) } ?? home
    }

    /// What the agent is told besides the words: where the user is, and to be brief.
    static func prompt(_ request: String) -> String {
        var lines = ["[Voice command] \(request)"]
        if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier {
            var front = "The app in front is \(app.localizedName ?? "unknown")"
            if let window = VoiceActionExecutor.focusedWindow(pid: app.processIdentifier),
               let title = VoiceActionExecutor.string(window, kAXTitleAttribute), !title.isEmpty {
                front += ", window “\(ComputerAction.preview(title, limit: 80))”"
            }
            lines.append(front + ".")
        }
        lines.append("The user said this aloud and is not reading along: act directly with the computer tools, do not ask for clarification unless the action cannot be undone, and answer in one short sentence in the user's language.")
        return lines.joined(separator: "\n")
    }

    private func watch(_ sessionId: LocalSessionID, request: String, after: UInt64 = 0) {
        agentWatch?.cancel()
        agentWatch = Task { [weak self] in
            var started = false
            let begun = ContinuousClock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let store = self.environment?.localAgent else { return }
                let state = store.session(sessionId)?.state
                if state == .running { started = true }
                if state == .waiting {
                    // An approval or a question: that is answered in D1V.
                    self.hud.show(.confirm, transcript: request, message: String(localized: "D1V needs your answer"), hideAfter: .seconds(5))
                    SystemIntegrationCenter.shared.openSession(sessionId)
                    return
                }
                let waited = ContinuousClock.now - begun
                // A turn that fails at once (no model for the folder) never shows as running.
                let recent = store.transcript(for: sessionId).items.filter { $0.seq > after }
                let problem = recent.compactMap { item -> String? in
                    if case .error(let message) = item.kind { return message }
                    return nil
                }.last
                if let problem {
                    let noModel = problem.localizedCaseInsensitiveContains("no model")
                    let line = noModel ? String(localized: "No model is set up for the agent. Open D1V and choose one.") : ComputerAction.preview(problem, limit: 160)
                    self.log.info("voice: agent failed: \(problem, privacy: .public)")
                    self.lastReport = Report(transcript: request, outcome: line, route: "Agent", milliseconds: Self.milliseconds(begun, .now))
                    self.hud.show(.failed, transcript: request, message: line, hideAfter: .seconds(5))
                    // Without a model the session cannot answer: next time a new voice
                    // session starts in a folder that has one.
                    self.agentSessionId = nil
                    if noModel { VoiceSession.storedId = "" }
                    return
                }
                if recent.contains(where: { if case .turnFinished = $0.kind { return true } else { return false } }) { started = true }
                if (started && state == .idle) || state == .interrupted || (!started && waited > .seconds(20)) || state == nil {
                    let items = store.transcript(for: sessionId).items
                    var answer = ""
                    if let end = LocalTurnAnswer.endSeqs(for: items).compactMap({ $0 }).last {
                        answer = LocalTurnAnswer.spoken(LocalTurnAnswer.text(endingAt: end, in: items))
                    }
                    let failed = state != .idle || !started
                    let line = answer.isEmpty ? (failed ? String(localized: "Stopped") : String(localized: "Done")) : ComputerAction.preview(answer, limit: 160)
                    self.hud.show(failed ? .failed : .done, transcript: request, message: line, hideAfter: .seconds(answer.count > 40 ? 6 : 3))
                    return
                }
            }
        }
    }

    private func stopAgent(announce: Bool) {
        guard agentIsRunning, let id = agentSessionId else { return }
        environment?.localAgent.interrupt(id)
        agentWatch?.cancel()
        if announce { hud.show(.failed, transcript: "", message: String(localized: "Stopped"), hideAfter: .milliseconds(1_200)) }
    }

    // MARK: Testing

    /// Runs a sentence as if it had just been said (Settings' "Try a command" and tests).
    func perform(_ sentence: String) async {
        let released = ContinuousClock.now
        switch VoiceCommandRouter.route(sentence, context: context()) {
        case .empty: break
        case .local(let steps): await run(steps, transcript: sentence, released: released)
        case .agent(let request): await ask(request, released: released)
        }
    }
}
#endif
