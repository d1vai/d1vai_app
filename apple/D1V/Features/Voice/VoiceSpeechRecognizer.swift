#if os(macOS)
import AVFoundation
import Speech
import os

/// Listens while the hotkey is held and returns what was said.
///
/// Recognition runs on this Mac when the language supports it (`requiresOnDeviceRecognition`):
/// nothing leaves the machine and there is no network wait. App names and command words are
/// given as contextual strings, so "打开 Chrome" is not heard as something else.
///
/// The microphone opens on key down and closes on key up; nothing is recorded in between.
@MainActor
final class VoiceSpeechRecognizer {
    enum Failure: Error, Equatable {
        case microphoneDenied
        case speechDenied
        case unavailable
        case engine(String)
    }

    /// What each language hears, while talking.
    var onPartial: (([VoiceHeard]) -> Void)?
    /// Input level, 0…1, a few times a second.
    var onLevel: ((Float) -> Void)?
    /// Each transcript exactly as the recognizer reported it (rehearsals).
    var onRawPartial: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private struct Stream {
        var heard: VoiceHeard
        /// No more sound is coming; the recognizer closes its sentence.
        let endAudio: () -> Void
        let cancel: () -> Void
        var isFinal: Bool
        var joiner = VoiceTranscriptJoiner()
    }

    /// Languages whose newer dictation model is on this Mac (macOS 26 and later).
    private var analyzerReady: Set<String> = []
    /// The live streams settle their text themselves and say when they are done.
    private var usesAnalyzer = false
    var settlesItself: Bool { usesAnalyzer }
    private let log = Logger(subsystem: "ai.d1v.d1vaiapp", category: "voice")

    private var streams: [Stream] = []
    private var recording: Recording?
    private var hints: [String] = []
    private var dictation = false
    /// The recognizer closed the sentence itself (it heard the end, or nothing at all).
    var hasEnded: Bool { !streams.isEmpty && streams.allSatisfy(\.isFinal) }
    /// Loudest level (0…1) and recognizer errors of the last hold, for the log.
    private(set) var peakLevel: Float = 0
    private(set) var errors: [String] = []
    private var recognizers: [String: SFSpeechRecognizer] = [:]
    private var changed: CheckedContinuation<Void, Never>?
    private var generation = 0
    private(set) var isListening = false
    /// When the microphone opened, for the latency log.
    private(set) var startedAt: ContinuousClock.Instant?

    // MARK: Permissions

    static var microphoneStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    static var speechStatus: SFSpeechRecognizerAuthorizationStatus { SFSpeechRecognizer.authorizationStatus() }
    static var isAuthorized: Bool { microphoneStatus == .authorized && speechStatus == .authorized }

    /// Asks for whatever has not been asked yet; true when both are allowed.
    static func requestAccess() async -> Bool {
        if microphoneStatus == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        if speechStatus == .notDetermined {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
            }
        }
        return isAuthorized
    }

    // MARK: Language

    /// Languages offered in Settings: (identifier, name).
    static let languages: [(id: String, name: String)] = [
        ("zh-CN", "普通话"), ("en-US", "English (US)"), ("zh-TW", "國語"), ("zh-HK", "粵語"), ("en-GB", "English (UK)"), ("ja-JP", "日本語"), ("ko-KR", "한국어"),
    ]

    /// The language to listen for: the setting, else the first preferred language that is offered.
    static func resolvedLanguage(setting: String?, preferred: [String] = Locale.preferredLanguages) -> String {
        if let setting, !setting.isEmpty, setting != "auto" { return setting }
        for language in preferred {
            let lowered = language.lowercased()
            if lowered.hasPrefix("zh-hans") { return "zh-CN" }
            if lowered.hasPrefix("zh-hant-hk") || lowered.hasPrefix("yue") { return "zh-HK" }
            if lowered.hasPrefix("zh-hant") { return "zh-TW" }
            if lowered.hasPrefix("zh") { return "zh-CN" }
            if lowered.hasPrefix("en-gb") { return "en-GB" }
            if lowered.hasPrefix("en") { return "en-US" }
            if lowered.hasPrefix("ja") { return "ja-JP" }
            if lowered.hasPrefix("ko") { return "ko-KR" }
        }
        return "en-US"
    }

    /// The languages to listen for. "Same as the Mac" takes the first two of the user's
    /// languages that are offered (say English and 普通话), a chosen language just that one.
    static func resolvedLanguages(setting: String?, preferred: [String] = Locale.preferredLanguages) -> [String] {
        if let setting, !setting.isEmpty, setting != "auto" { return [setting] }
        var result: [String] = []
        for language in preferred {
            let resolved = resolvedLanguage(setting: nil, preferred: [language])
            // A language this list does not offer falls back to English; skip those.
            let lowered = language.lowercased()
            guard lowered.hasPrefix("en") || resolved != "en-US" else { continue }
            if !result.contains(resolved) { result.append(resolved) }
        }
        // Mandarin once: 普通话 when the user reads Simplified at all (commands are matched in it).
        if result.contains("zh-CN") { result.removeAll { $0 == "zh-TW" } }
        result = Array(result.prefix(2))
        return result.isEmpty ? ["en-US"] : result
    }

    private func recognizer(for language: String) -> SFSpeechRecognizer? {
        if let known = recognizers[language] { return known }
        let made = SFSpeechRecognizer(locale: Locale(identifier: language))
        recognizers[language] = made
        return made
    }

    /// Whether `language` is recognized on this Mac without the network.
    func isOnDevice(_ language: String) -> Bool {
        recognizer(for: language)?.supportsOnDeviceRecognition ?? false
    }

    /// Creates the recognizer ahead of the first key press (it loads a model). The audio engine
    /// is left alone: preparing it before it has a tap raises an exception.
    func warmUp(language: String) {
        _ = recognizer(for: language)
        guard #available(macOS 26.0, *), !UserDefaults.standard.bool(forKey: "local.voice.legacyDictation") else { return }
        Task { [weak self] in
            let ready = await VoiceAnalyzerStream.isReady(language: language)
            if ready { self?.analyzerReady.insert(language) }
            self?.log.info("voice: new dictation model for \(language, privacy: .public): \(ready ? "ready" : "not on this Mac", privacy: .public)")
        }
    }

    /// Waits until it is known which languages have the newer dictation model (rehearsals
    /// start listening right after launch).
    func prepare(languages: [String]) async {
        guard #available(macOS 26.0, *), !UserDefaults.standard.bool(forKey: "local.voice.legacyDictation") else { return }
        for language in languages where await VoiceAnalyzerStream.isReady(language: language) { analyzerReady.insert(language) }
    }

    // MARK: Listening

    /// Opens the microphone and recognizes in the first of `languages` that is available while
    /// the user talks. The audio is kept, so `again(language:)` can hear the same sentence in
    /// another language afterwards (two on-device recognizers cannot listen at once: the second
    /// reports "No speech detected").
    ///
    /// With `file`, the recording is played into the recognizer at its own pace instead of the
    /// microphone (rehearsals: the same path, no sound, no microphone).
    func start(languages: [String], hints: [String], dictation: Bool = false, file: URL? = nil) throws {
        self.dictation = dictation
        cancel()
        guard file != nil || Self.microphoneStatus == .authorized else { throw Failure.microphoneDenied }
        guard Self.speechStatus == .authorized else { throw Failure.speechDenied }
        let available = languages.compactMap { language -> (String, SFSpeechRecognizer)? in
            guard let recognizer = recognizer(for: language), recognizer.isAvailable else { return nil }
            return (language, recognizer)
        }
        guard !available.isEmpty else { throw Failure.unavailable }
        let ready = Array(available.prefix(1))
        self.hints = hints
        let recording = Recording()
        self.recording = recording

        generation += 1
        let current = generation
        streams = []
        usesAnalyzer = false
        var sinks: [@Sendable (AVAudioPCMBuffer) -> Void] = []
        for (index, (language, recognizer)) in ready.enumerated() {
            sinks.append(open(language: language, recognizer: recognizer, index: index, generation: current))
        }
        let feed = Feed(recording: recording, sinks: sinks)
        self.feed = feed
        peakLevel = 0
        errors = []
        if let file {
            let levels = LevelMeter { [weak self] level in
                Task { @MainActor in
                    guard let self else { return }
                    self.peakLevel = max(self.peakLevel, level)
                    self.onLevel?(level)
                }
            }
            let audio = try AVAudioFile(forReading: file)
            fileFeed = Task.detached {
                let format = audio.processingFormat
                while !Task.isCancelled, audio.framePosition < audio.length,
                      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048) {
                    do { try audio.read(into: buffer) } catch { break }
                    guard buffer.frameLength > 0 else { break }
                    feed.add(buffer)
                    levels.feed(buffer)
                    try? await Task.sleep(for: .seconds(Double(buffer.frameLength) / format.sampleRate))
                }
            }
        } else {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.engine("No microphone.") }
        input.removeTap(onBus: 0)
        let levels = LevelMeter { [weak self] level in
            Task { @MainActor in
                guard let self else { return }
                self.peakLevel = max(self.peakLevel, level)
                self.onLevel?(level)
            }
        }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            feed.add(buffer)
            levels.feed(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw Failure.engine(error.localizedDescription)
        }
        }

        isListening = true
        startedAt = .now
    }

    private func request(for recognizer: SFSpeechRecognizer, partial: Bool) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = partial
        // A command is a few words without punctuation; dictation is prose.
        request.taskHint = dictation ? .dictation : .search
        request.contextualStrings = dictation ? [] : hints
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = dictation
        return request
    }

    /// Starts listening in `language` and returns where its sound goes.
    private func open(language: String, recognizer: SFSpeechRecognizer, index: Int, generation current: Int) -> @Sendable (AVAudioPCMBuffer) -> Void {
        if dictation, #available(macOS 26.0, *), analyzerReady.contains(language) {
            usesAnalyzer = true
            let stream = VoiceAnalyzerStream(language: language, onText: { [weak self] text, confidence in
                guard let self, self.generation == current, index < self.streams.count else { return }
                self.onRawPartial?(text)
                self.streams[index].heard.text = text
                if confidence > 0 { self.streams[index].heard.confidence = confidence }
                self.onPartial?(self.heard)
                self.changed?.resume()
                self.changed = nil
            }, onEnd: { [weak self] problem in
                guard let self, self.generation == current, index < self.streams.count else { return }
                if let problem { self.errors.append(problem) }
                self.streams[index].isFinal = true
                self.changed?.resume()
                self.changed = nil
            })
            streams.append(Stream(heard: VoiceHeard(language: language, text: "", confidence: 0),
                                  endAudio: { stream.endAudio() }, cancel: { stream.cancel() }, isFinal: false))
            return { stream.append($0) }
        }
        let request = request(for: recognizer, partial: true)
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let segments = result?.bestTranscription.segments ?? []
            let confidence = segments.isEmpty ? 0 : Double(segments.reduce(Float(0)) { $0 + $1.confidence }) / Double(segments.count)
            let final = result?.isFinal ?? false
            let failed = error != nil
            let problem = error.map { "\(language): \(($0 as NSError).domain) \(($0 as NSError).code) \($0.localizedDescription)" }
            Task { @MainActor in
                guard let self, self.generation == current, index < self.streams.count else { return }
                if let problem { self.errors.append(problem) }
                if let text, !text.isEmpty || self.streams[index].heard.text.isEmpty {
                    // A long dictation with pauses: keep what was said before a restart.
                    self.onRawPartial?(text)
                    self.streams[index].joiner.feed(text)
                    self.streams[index].heard.text = self.streams[index].joiner.text
                    if confidence > 0 { self.streams[index].heard.confidence = confidence }
                    self.onPartial?(self.heard)
                }
                if final || failed { self.streams[index].isFinal = true }
                self.changed?.resume()
                self.changed = nil
            }
        }
        streams.append(Stream(heard: VoiceHeard(language: language, text: "", confidence: 0),
                              endAudio: { request.endAudio() }, cancel: { task.cancel() }, isFinal: false))
        return { request.append($0) }
    }

    /// The language listening now.
    var liveLanguage: String? { streams.first?.heard.language }

    /// Listens in `language` from here on, and hears in it everything said since the key went
    /// down: the recorded sound is played to the new recognizer, which catches up in a moment.
    @discardableResult
    func relisten(in language: String) -> Bool {
        guard isListening, let feed, let recognizer = recognizer(for: language), recognizer.isAvailable else { return false }
        streams.forEach { $0.cancel() }
        streams = []
        generation += 1
        usesAnalyzer = false
        feed.replace(with: open(language: language, recognizer: recognizer, index: 0, generation: generation))
        return true
    }

    /// What each language heard so far.
    var heard: [VoiceHeard] { streams.map(\.heard) }
    private var allFinal: Bool { streams.allSatisfy(\.isFinal) }

    /// Closes the microphone and returns what each language heard.
    ///
    /// The key is already up, so the sentence is over: wait for the final results, but no longer
    /// than `settle` after the last change and `limit` in all. When what was heard so far is
    /// already a complete command (`isComplete`), `quickSettle` is enough: the recognizer runs
    /// about a tenth of a second behind the microphone, so little can still change.
    func finish(settle: Duration = .milliseconds(280), quickSettle: Duration = .milliseconds(110), limit: Duration = .milliseconds(1_200),
                isComplete: ([VoiceHeard]) -> Bool = { _ in false }) async -> [VoiceHeard] {
        guard isListening else { return heard }
        stopAudio()
        streams.forEach { $0.endAudio() }
        let closing = ContinuousClock.now
        defer {
            let took = ContinuousClock.now - closing
            let ms = Int(took.components.seconds) * 1_000 + Int(took.components.attoseconds / 1_000_000_000_000_000)
            log.info("voice: closed in \(ms) ms (\(self.usesAnalyzer ? "new model" : "classic", privacy: .public))")
        }
        // Prose takes the recognizer longer to close than a command, and its last words are
        // the ones still on their way: a dictation waits longer before it is typed.
        let settle = dictation ? max(settle, .milliseconds(700)) : settle
        let limit = dictation ? max(limit, .milliseconds(2_500)) : limit
        let deadline = ContinuousClock.now + limit
        while !allFinal, ContinuousClock.now < deadline {
            // The newer model says when its last words are in: wait for that, not for silence.
            if usesAnalyzer {
                _ = await waitForChange(upTo: deadline - ContinuousClock.now)
                continue
            }
            let wait = isComplete(heard) ? quickSettle : settle
            let arrived = await waitForChange(upTo: min(wait, deadline - ContinuousClock.now))
            if !arrived { break }
        }
        let result = heard
        streams.forEach { $0.cancel() }
        streams = []
        generation += 1
        return result
    }

    /// Hears the sentence just recorded once more, in `language`. The audio is all there, so
    /// this takes a fraction of the time it took to say.
    func again(language: String, limit: Duration = .milliseconds(1_500)) async -> VoiceHeard? {
        guard let recording, let recognizer = recognizer(for: language), recognizer.isAvailable else { return nil }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.taskHint = dictation ? .dictation : .search
        request.contextualStrings = dictation ? [] : hints
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = dictation
        for buffer in recording.buffers { request.append(buffer) }
        request.endAudio()
        let once = Once()
        var task: SFSpeechRecognitionTask?
        let heard: VoiceHeard? = await withCheckedContinuation { continuation in
            once.continuation = continuation
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let segments = result.bestTranscription.segments
                    let confidence = segments.isEmpty ? 0 : Double(segments.reduce(Float(0)) { $0 + $1.confidence }) / Double(segments.count)
                    once.finish(VoiceHeard(language: language, text: result.bestTranscription.formattedString, confidence: confidence))
                } else if error != nil {
                    once.finish(nil)
                }
            }
            Task {
                try? await Task.sleep(for: limit)
                once.finish(nil)
            }
        }
        task?.cancel()
        return heard
    }

    /// Recognizes a recorded sentence from a file, the way a command is heard (for rehearsals).
    func hear(file: URL, language: String, hints: [String], limit: Duration = .seconds(6)) async -> VoiceHeard? {
        guard let recognizer = recognizer(for: language), recognizer.isAvailable else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        request.taskHint = .search
        request.contextualStrings = hints
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        let once = Once()
        var task: SFSpeechRecognitionTask?
        let heard: VoiceHeard? = await withCheckedContinuation { continuation in
            once.continuation = continuation
            task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let segments = result.bestTranscription.segments
                    let confidence = segments.isEmpty ? 0 : Double(segments.reduce(Float(0)) { $0 + $1.confidence }) / Double(segments.count)
                    once.finish(VoiceHeard(language: language, text: result.bestTranscription.formattedString, confidence: confidence))
                } else if error != nil {
                    once.finish(nil)
                }
            }
            Task {
                try? await Task.sleep(for: limit)
                once.finish(nil)
            }
        }
        task?.cancel()
        return heard
    }

    func cancel() {
        guard isListening || !streams.isEmpty else { return }
        stopAudio()
        streams.forEach { $0.cancel() }
        streams = []
        generation += 1
        changed?.resume()
        changed = nil
    }

    private func stopAudio() {
        isListening = false
        if let fileFeed {
            fileFeed.cancel()
            self.fileFeed = nil
            return
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private var fileFeed: Task<Void, Never>?
    private var feed: Feed?

    /// Returns when the recording given to `start` has been played to its end.
    func waitForFile() async { await fileFeed?.value }

    /// True when a result arrived before the time ran out.
    private func waitForChange(upTo duration: Duration) async -> Bool {
        let before = heard
        let wasFinal = streams.map(\.isFinal)
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.changed?.resume()
            self?.changed = nil
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            changed?.resume()
            changed = continuation
        }
        timer.cancel()
        return heard != before || streams.map(\.isFinal) != wasFinal
    }

    // MARK: Files (tests and benchmarks)

    /// Recognizes a recording, with the same settings as live listening.
    func transcribe(file: URL, language: String, hints: [String]) async throws -> String {
        guard Self.speechStatus == .authorized else { throw Failure.speechDenied }
        guard let recognizer = recognizer(for: language), recognizer.isAvailable else { throw Failure.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.shouldReportPartialResults = false
        request.taskHint = .search
        request.contextualStrings = hints
        request.addsPunctuation = false
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if let error {
                    resumed = true
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

/// Root-mean-square level of the microphone, reported about twelve times a second.
/// The audio of one hold, kept for a second language. Filled on the audio thread.
/// Where the microphone's sound goes: the recording, and whichever requests are listening.
private final class Feed: @unchecked Sendable {
    private let lock = NSLock()
    private let recording: Recording
    private var sinks: [@Sendable (AVAudioPCMBuffer) -> Void]

    init(recording: Recording, sinks: [@Sendable (AVAudioPCMBuffer) -> Void]) {
        self.recording = recording
        self.sinks = sinks
    }

    func add(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        for sink in sinks { sink(buffer) }
        recording.add(buffer)
    }

    /// `request` gets all that was recorded and then the live sound; nothing falls between.
    func replace(with sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        lock.lock(); defer { lock.unlock() }
        for buffer in recording.buffers { sink(buffer) }
        sinks = [sink]
    }
}

private final class Recording: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AVAudioPCMBuffer] = []
    private var frames: AVAudioFrameCount = 0

    func add(_ buffer: AVAudioPCMBuffer) {
        // The tap reuses its buffer, so keep a copy; a minute at most.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        if let from = buffer.floatChannelData, let to = copy.floatChannelData {
            for channel in 0..<channels { memcpy(to[channel], from[channel], Int(buffer.frameLength) * MemoryLayout<Float>.size) }
        } else if let from = buffer.int16ChannelData, let to = copy.int16ChannelData {
            for channel in 0..<channels { memcpy(to[channel], from[channel], Int(buffer.frameLength) * MemoryLayout<Int16>.size) }
        } else { return }
        lock.lock(); defer { lock.unlock() }
        guard Double(frames) < buffer.format.sampleRate * 60 else { return }
        frames += buffer.frameLength
        stored.append(copy)
    }

    var buffers: [AVAudioPCMBuffer] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}

/// Resumes a continuation once, whichever of the result and the time limit comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<VoiceHeard?, Never>?

    func finish(_ value: VoiceHeard?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }
}

private final class LevelMeter: @unchecked Sendable {
    private let report: (Float) -> Void
    private var last = DispatchTime.now()

    init(report: @escaping (Float) -> Void) { self.report = report }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - last.uptimeNanoseconds > 80_000_000 else { return }
        last = now
        guard let data = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for index in stride(from: 0, to: count, by: 4) { sum += data[index] * data[index] }
        let rms = sqrt(sum / Float(count / 4 + 1))
        // Speech sits around -40…-10 dB; map that to 0…1.
        let decibels = 20 * log10(max(rms, 0.000_01))
        report(min(max((decibels + 50) / 40, 0), 1))
    }
}
#endif
