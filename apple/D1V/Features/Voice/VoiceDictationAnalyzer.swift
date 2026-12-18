#if os(macOS)
@preconcurrency import AVFoundation
import Speech

/// Dictation with the system's newer speech model (macOS 26 and later).
///
/// It settles what was said piece by piece while the user talks, so the caption grows instead
/// of being rewritten, a pause does not start the text over, and after the key is released
/// only the last piece is still open: there is no fixed wait for "the recognizer is done".
@available(macOS 26.0, *)
final class VoiceAnalyzerStream: @unchecked Sendable {
    private struct Sound: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    static func transcriber(for locale: Locale) -> DictationTranscriber {
        var preset = DictationTranscriber.Preset.progressiveShortDictation
        preset.attributeOptions.insert(.transcriptionConfidence)
        return DictationTranscriber(locale: locale, preset: preset)
    }

    /// Whether the model for `language` can be used by this app. The system keeps the models
    /// and hands them out per app: one that is offered but not yet this app's is asked for
    /// (a download only when the Mac does not have it), and until then the answer is no.
    static func isReady(language: String) async -> Bool {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { return false }
        let module = transcriber(for: locale)
        switch await AssetInventory.status(forModules: [module]) {
        case .installed:
            return true
        case .supported, .downloading:
            guard let request = try? await AssetInventory.assetInstallationRequest(supporting: [module]) else {
                return await AssetInventory.status(forModules: [module]) == .installed
            }
            try? await request.downloadAndInstall()
            return await AssetInventory.status(forModules: [module]) == .installed
        default:
            return false
        }
    }

    private let sounds: AsyncStream<Sound>
    private let incoming: AsyncStream<Sound>.Continuation
    private var work: Task<Void, Never>?

    /// `onText` gets all that was heard so far and how sure the model is (0 when it does not
    /// say); `onEnd` is called once, when the last words are in or the model gave up.
    init(language: String, onText: @escaping @MainActor (String, Double) -> Void, onEnd: @escaping @MainActor (String?) -> Void) {
        (sounds, incoming) = AsyncStream.makeStream(of: Sound.self)
        let sounds = sounds
        work = Task {
            do {
                guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
                    await onEnd("\(language): not offered by the dictation model")
                    return
                }
                let transcriber = Self.transcriber(for: locale)
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    await onEnd("\(language): no audio format")
                    return
                }
                let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
                let results = Task {
                    var settled = ""
                    var sureness: [Double] = []
                    do {
                        for try await result in transcriber.results {
                            let piece = String(result.text.characters)
                            let confidences = result.text.runs.compactMap { $0.transcriptionConfidence }
                            let text: String
                            if result.isFinal {
                                settled = Self.join(settled, piece)
                                sureness.append(contentsOf: confidences)
                                text = settled
                            } else {
                                text = Self.join(settled, piece)
                            }
                            let all = sureness + (result.isFinal ? [] : confidences)
                            let confidence = all.isEmpty ? 0 : all.reduce(0, +) / Double(all.count)
                            await onText(text, confidence)
                        }
                    } catch {}
                }
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                try await analyzer.prepareToAnalyze(in: format)
                try await analyzer.start(inputSequence: input)
                // What was said while the model loaded waits in `sounds`.
                let converter = Converter(to: format)
                for await sound in sounds {
                    if let converted = converter.convert(sound.buffer) { feed.yield(AnalyzerInput(buffer: converted)) }
                }
                feed.finish()
                if Task.isCancelled {
                    await analyzer.cancelAndFinishNow()
                    results.cancel()
                    return
                }
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                await results.value
                await onEnd(nil)
            } catch {
                await onEnd("\(language): \(error.localizedDescription)")
            }
        }
    }

    /// The microphone's next piece of sound. The tap reuses its buffer, so a copy is kept.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        let channels = Int(buffer.format.channelCount)
        if let from = buffer.floatChannelData, let to = copy.floatChannelData {
            for channel in 0..<channels { memcpy(to[channel], from[channel], Int(buffer.frameLength) * MemoryLayout<Float>.size) }
        } else if let from = buffer.int16ChannelData, let to = copy.int16ChannelData {
            for channel in 0..<channels { memcpy(to[channel], from[channel], Int(buffer.frameLength) * MemoryLayout<Int16>.size) }
        } else { return }
        incoming.yield(Sound(buffer: copy))
    }

    /// The key is up: the model finishes what it has and then reports its end.
    func endAudio() { incoming.finish() }

    func cancel() {
        work?.cancel()
        incoming.finish()
    }

    /// Pieces are joined with a space where the script uses spaces.
    static func join(_ settled: String, _ next: String) -> String {
        let next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return settled }
        guard let last = settled.unicodeScalars.last, let first = next.unicodeScalars.first else { return next }
        if last.properties.isWhitespace || isUnspaced(last) || isUnspaced(first) { return settled + next }
        return settled + " " + next
    }

    /// CJK characters and full-width punctuation take no space between pieces.
    private static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3000...0x303F, 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0xAC00...0xD7AF, 0x1100...0x11FF: true
        default: false
        }
    }

    /// Brings the microphone's sound to the format the model wants.
    private final class Converter {
        private let target: AVAudioFormat
        private var converter: AVAudioConverter?

        init(to target: AVAudioFormat) { self.target = target }

        func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            if buffer.format == target { return buffer }
            if converter == nil || converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: target)
                converter?.primeMethod = .none
            }
            guard let converter else { return nil }
            let ratio = target.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
            var consumed = false
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard status != .error, error == nil, out.frameLength > 0 else { return nil }
            return out
        }
    }
}
#endif
