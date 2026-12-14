#if os(macOS)
import XCTest
@testable import D1V

final class ProviderSettingsTests: XCTestCase {
    // MARK: Known providers

    func testAddressesMatchTheirProviderByHost() {
        XCTAssertEqual(KnownProvider.match("https://api.openai.com/v1")?.id, "openai")
        XCTAssertEqual(KnownProvider.match("api.deepseek.com")?.id, "deepseek")
        XCTAssertEqual(KnownProvider.match("https://API.Anthropic.com/")?.id, "anthropic")
        XCTAssertEqual(KnownProvider.match("http://127.0.0.1:11434/v1")?.id, "ollama")
        XCTAssertEqual(KnownProvider.match("http://localhost:1234/v1")?.id, "lmstudio")
        XCTAssertNil(KnownProvider.match("http://localhost:9999/v1"))
        XCTAssertNil(KnownProvider.match("https://llm.mycompany.internal/v1"))
        XCTAssertNil(KnownProvider.match(""))
    }

    func testSuggestionsFollowNamesAliasesAndAddresses() {
        XCTAssertEqual(KnownProvider.suggestions(for: "").count, KnownProvider.all.count)
        XCTAssertTrue(KnownProvider.suggestions(for: "kimi").allSatisfy { $0.id.hasPrefix("moonshot") })
        XCTAssertEqual(KnownProvider.suggestions(for: "claude").map(\.id), ["anthropic"])
        XCTAssertTrue(KnownProvider.suggestions(for: "https://api.deep").map(\.id).contains("deepseek"))
        XCTAssertTrue(KnownProvider.suggestions(for: "智谱").map(\.id).contains("zhipu"))
        XCTAssertTrue(KnownProvider.suggestions(for: "nothing-like-this").isEmpty)
    }

    func testEveryKnownProviderHasAUsableAddress() {
        XCTAssertEqual(Set(KnownProvider.all.map(\.id)).count, KnownProvider.all.count)
        for provider in KnownProvider.all {
            var draft = ProviderDraft()
            draft.apply(provider)
            XCTAssertEqual(draft.known?.id, provider.id, provider.id)
            XCTAssertNotNil(draft.saveParams(), provider.id)
            XCTAssertTrue(provider.isLocal || provider.keyPage != nil, provider.id)
        }
    }

    // MARK: Draft

    func testAnUnknownAddressIsAThirdPartyProvider() {
        var draft = ProviderDraft()
        draft.address = "llm.mycompany.internal/v1/"
        draft.addressChanged()
        XCTAssertTrue(draft.isThirdParty)
        XCTAssertEqual(draft.normalizedAddress, "https://llm.mycompany.internal/v1")
        XCTAssertEqual(draft.effectiveName, "llm.mycompany.internal")
        XCTAssertEqual(draft.saveParams()?.baseURL, "https://llm.mycompany.internal/v1")

        draft.address = "localhost:8080/v1"
        XCTAssertEqual(draft.normalizedAddress, "http://localhost:8080/v1")
        // A bare word is a search, not a third-party address.
        draft.address = "kimi"
        XCTAssertFalse(draft.isThirdParty)
        XCTAssertNil(draft.saveParams())
        // A LAN server (vLLM, Ollama on another machine) speaks plain HTTP, like localhost.
        draft.address = "10.0.0.5:8000/v1"
        XCTAssertEqual(draft.normalizedAddress, "http://10.0.0.5:8000/v1")
        draft.address = "not a url"
        XCTAssertNil(draft.saveParams())
        XCTAssertEqual(draft.problem, .badAddress)
        draft.address = ""
        XCTAssertEqual(draft.problem, .noAddress)
    }

    func testPickingASuggestionFillsNameAndProtocolUntilTheUserTypesAName() {
        var draft = ProviderDraft()
        draft.apply(KnownProvider.all.first { $0.id == "anthropic" }!)
        XCTAssertEqual(draft.name, "Anthropic")
        XCTAssertEqual(draft.protocol, .anthropic)
        draft.address = "https://api.openai.com/v1"
        draft.addressChanged()
        XCTAssertEqual(draft.name, "OpenAI")
        draft.name = "Work OpenAI"
        draft.nameEdited = true
        draft.apply(KnownProvider.all.first { $0.id == "deepseek" }!)
        XCTAssertEqual(draft.name, "Work OpenAI")
    }

    func testEditingKeepsTheKeyButANewHostNeedsItAgain() {
        let saved = LocalModelProvider(id: "prov_1", name: "Mine", baseURL: "https://api.openai.com/v1",
                                       requestedProtocol: .chat, pinnedModels: ["gpt-a", "gpt-b"], isDefault: true)
        var draft = ProviderDraft(editing: saved)
        XCTAssertEqual(draft.modelsText, "gpt-a, gpt-b")
        let params = draft.saveParams()
        XCTAssertEqual(params?.id, "prov_1")
        XCTAssertNil(params?.apiKey)
        XCTAssertEqual(params?.models, ["gpt-a", "gpt-b"])
        XCTAssertEqual(params?.makeDefault, true)

        draft.address = "https://api.deepseek.com"
        XCTAssertTrue(draft.hostChanged)
        XCTAssertEqual(draft.problem, .keyNeededForNewHost)
        draft.key = "  sk-new  "
        XCTAssertNil(draft.problem)
        XCTAssertEqual(draft.saveParams()?.apiKey, "sk-new")
    }

    // MARK: Wire

    func testKeysAreNeverPrintedAndEmptyKeysNotSent() throws {
        let save = LocalProvidersSaveParams(name: "X", baseURL: "https://x", apiKey: "sk-secret")
        XCTAssertFalse(String(describing: save).contains("sk-secret"))
        XCTAssertFalse(String(reflecting: save).contains("sk-secret"))
        let test = LocalProvidersTestParams(baseURL: "https://x", apiKey: "sk-secret")
        XCTAssertFalse(String(describing: test).contains("sk-secret"))

        let encoder = JSONEncoder()
        let keep = try JSONSerialization.jsonObject(with: encoder.encode(LocalProvidersSaveParams(id: "p", name: "X", baseURL: "https://x", apiKey: "")))
        XCTAssertNil((keep as? [String: Any])?["api_key"])
        let sent = try JSONSerialization.jsonObject(with: encoder.encode(save)) as? [String: Any]
        XCTAssertEqual(sent?["api_key"] as? String, "sk-secret")
        XCTAssertEqual(sent?["base_url"] as? String, "https://x")
        XCTAssertEqual(sent?["protocol"] as? String, "auto")
    }

    func testProfileFieldsDecodeAndOlderDaemonsStillDecode() throws {
        let json = #"{"providers":[{"id":"p","name":"Mine","kind":"profile","available":true,"protocol":"chat","models":[],"base_url":"https://x/v1","requested_protocol":"anthropic","pinned_models":["m"],"is_default":true},{"id":"q","name":"Old","kind":"profile","available":true,"protocol":"chat","models":[]}]}"#
        let result = try JSONDecoder().decode(LocalModelsListResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.providers[0].baseURL, "https://x/v1")
        XCTAssertEqual(result.providers[0].requestedProtocol, .anthropic)
        XCTAssertEqual(result.providers[0].pinnedModels, ["m"])
        XCTAssertTrue(result.providers[0].isDefault)
        XCTAssertNil(result.providers[1].baseURL)
        XCTAssertFalse(result.providers[1].isDefault)

        let failed = try JSONDecoder().decode(LocalProvidersTestResult.self, from: Data(#"{"ok":false,"error":"401"}"#.utf8))
        XCTAssertFalse(failed.ok)
        XCTAssertEqual(failed.error, "401")
    }
}
#endif
