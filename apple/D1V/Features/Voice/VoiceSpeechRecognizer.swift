#if os(macOS)
import AVFoundation
import Speech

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

    /// Latest text while talking.
    var onPartial: ((String) -> Void)?
    /// Input level, 0…1, a few times a second.
    var onLevel: ((Float) -> Void)?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizers: [String: SFSpeechRecognizer] = [:]
    private var latest = ""
    private var isFinal = false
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

    /// Creates the recognizer ahead of the first key press (it loads a model).
    func warmUp(language: String) {
        _ = recognizer(for: language)
        engine.prepare()
    }

    // MARK: Listening

    func start(language: String, hints: [String]) throws {
        cancel()
        guard Self.microphoneStatus == .authorized else { throw Failure.microphoneDenied }
        guard Self.speechStatus == .authorized else { throw Failure.speechDenied }
        guard let recognizer = recognizer(for: language), recognizer.isAvailable else { throw Failure.unavailable }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .search
        request.contextualStrings = hints
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = false

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.engine("No microphone.") }
        input.removeTap(onBus: 0)
        let levels = LevelMeter { [weak self] level in
            Task { @MainActor in self?.onLevel?(level) }
        }
        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            request.append(buffer)
            levels.feed(buffer)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw Failure.engine(error.localizedDescription)
        }

        generation += 1
        let current = generation
        latest = ""
        isFinal = false
        self.request = request
        isListening = true
        startedAt = .now
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                if let text, !text.isEmpty || self.latest.isEmpty {
                    self.latest = text
                    self.onPartial?(text)
                }
                if final || failed { self.isFinal = true }
                self.changed?.resume()
                self.changed = nil
            }
        }
    }

    /// Closes the microphone and returns the transcript.
    ///
    /// The key is already up, so the sentence is over: wait for the final result, but no longer
    /// than `settle` after the last change and `limit` in all. When what was heard so far is
    /// already a complete command (`isComplete`), `quickSettle` is enough: the recognizer runs
    /// about a tenth of a second behind the microphone, so little can still change.
    func finish(settle: Duration = .milliseconds(280), quickSettle: Duration = .milliseconds(110), limit: Duration = .milliseconds(1_200),
                isComplete: (String) -> Bool = { _ in false }) async -> String {
        guard isListening else { return latest }
        stopAudio()
        request?.endAudio()
        let deadline = ContinuousClock.now + limit
        while !isFinal, ContinuousClock.now < deadline {
            let wait = !latest.isEmpty && isComplete(latest) ? quickSettle : settle
            let arrived = await waitForChange(upTo: min(wait, deadline - ContinuousClock.now))
            if !arrived { break }
        }
        let text = latest
        task?.cancel()
        task = nil
        request = nil
        generation += 1
        return text
    }

    func cancel() {
        guard isListening || task != nil else { return }
        stopAudio()
        task?.cancel()
        task = nil
        request = nil
        generation += 1
        changed?.resume()
        changed = nil
    }

    private func stopAudio() {
        isListening = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// True when a result arrived before the time ran out.
    private func waitForChange(upTo duration: Duration) async -> Bool {
        let before = latest
        let wasFinal = isFinal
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
        return latest != before || isFinal != wasFinal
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
