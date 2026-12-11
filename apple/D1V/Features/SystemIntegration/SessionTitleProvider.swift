#if os(macOS)
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Offers the daemon the `titler` capability: session titles written by the on-device model.
///
/// Uses its own connection to the daemon (client `app-titler`), which only answers `provider.call`.
/// Registered only when the setting is on and the system model is available (macOS 26+ with
/// Apple Intelligence); otherwise nothing registers and the daemon uses the cloud model.
@MainActor
final class SessionTitleProvider {
    private var client: LocalClient?
    private var drain: Task<Void, Never>?

    var isRunning: Bool { client != nil }

    /// Whether this Mac can write titles itself.
    static var isModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Starts or stops offering the capability to match the setting and the model.
    func update(enabled: Bool) {
        let shouldRun = enabled && LocalWorkbench.isAvailable && Self.isModelAvailable
        if shouldRun, client == nil {
            start()
        } else if !shouldRun, let client {
            self.client = nil
            drain?.cancel()
            drain = nil
            // The daemon forgets a provider when its connection closes.
            Task { await client.stop() }
        }
    }

    private func start() {
        let socket = LocalDaemonPaths.socket().path
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientName: "app-titler")
        self.client = client
        drain = Task {
            await client.setProviderHandler { call in try await SessionTitleProvider.answer(call) }
            // Remembered by the client and sent again after every (re)connect.
            try? await client.registerProvider(SessionTitleRules.registration)
            await client.start()
            // Nobody reads this connection's notifications; drain them until cancelled.
            for await _ in client.notifications {}
        }
    }

    /// Answers one `provider.call`.
    nonisolated static func answer(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        guard call.tool == SessionTitleRules.toolName else {
            throw LocalRPCError(code: .methodNotFound, message: "titler has no tool \(call.tool)")
        }
        let request = try SessionTitleRequest(arguments: call.arguments)
        let (emoji, title) = try await generate(request)
        let result = try SessionTitleRules.result(emoji: emoji, title: title, request: request)
        return LocalProviderResult(ok: true, output: try SessionTitleRules.outputJSON(result))
    }

    nonisolated private static func generate(_ request: SessionTitleRequest) async throws -> (String, String) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else {
                throw LocalRPCError(code: .unavailable, message: "the on-device model is not available")
            }
            let generated = try await OnDeviceSessionTitler.generate(request)
            return (generated.emoji, generated.title)
        }
        #endif
        throw LocalRPCError(code: .unavailable, message: "the on-device model needs macOS 26")
    }
}

#if canImport(FoundationModels)
/// Guided generation target: the model fills exactly these two fields.
@available(macOS 26.0, *)
@Generable
struct GeneratedSessionTitle {
    @Guide(description: "Exactly one emoji, copied from the list of allowed emojis.")
    var emoji: String
    @Guide(description: "A short title: 3 to 8 words, or at most 16 Chinese, Japanese or Korean characters. No trailing punctuation.")
    var title: String
}

@available(macOS 26.0, *)
enum OnDeviceSessionTitler {
    static let instructions = """
    You name coding sessions. Read the start of the conversation and answer with a short, specific \
    title of what the user wants done, in the user's language, and one fitting emoji from the allowed list.
    """

    static func generate(_ request: SessionTitleRequest) async throws -> GeneratedSessionTitle {
        let session = LanguageModelSession(instructions: instructions)
        let response = try await session.respond(to: SessionTitleRules.prompt(for: request), generating: GeneratedSessionTitle.self,
                                                 options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 120))
        return response.content
    }
}
#endif
#endif
