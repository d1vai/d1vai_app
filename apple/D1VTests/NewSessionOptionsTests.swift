#if os(macOS)
import AppKit
import XCTest
@testable import D1V

/// The pure rules of the New Session page and the session option menus, and the wire shapes of
/// `models.list`, `env.status`, `env.merge` and the new session fields (old and new daemons).
final class NewSessionOptionsTests: XCTestCase {
    @MainActor
    func testSystemAccessGuideStaysNonmodalAndCanReopenAfterClosing() {
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        parent.makeKeyAndOrderFront(nil)
        defer { parent.close() }

        let guide = BypassSystemAccess.shared
        let window = guide.present()
        XCTAssertNil(window.sheetParent)
        XCTAssertNil(parent.attachedSheet)
        XCTAssertTrue(guide.present() === window)
        window.close()

        let reopened = guide.present()
        defer { reopened.close() }
        XCTAssertFalse(reopened === window)
        XCTAssertTrue(reopened.isVisible)
    }

    func testSearchAcrossProviderAndModelIdentifiers() {
        let model = LocalModelInfo(id: "vendor/flash-v3", name: "Fast")
        let provider = LocalModelProvider(id: "local:test", name: "Studio", models: [model])
        XCTAssertTrue(ModelSearch(" STUDIO  flash ").matches(model, of: provider))
        XCTAssertTrue(ModelSearch("local:test FAST").matches(model, of: provider))
        XCTAssertFalse(ModelSearch("studio opus").matches(model, of: provider))
    }

    func testLocalAgentSelectionTravelsWithMessage() throws {
        let params = try encode(LocalModelsListParams(cwd: nil))
        XCTAssertEqual(params["include_agents"] as? Bool, true)
        let catalog = try decode(LocalModelsListResult.self, #"{"providers":[{"id":"agent:opencode","name":"OpenCode","kind":"agent","available":true,"protocol":"chat","models":[{"id":"deepseek/chat"}]}]}"#)
        let provider = try XCTUnwrap(catalog.providers.first)
        XCTAssertEqual(provider.kind, .agent)
        var message = LocalSessionsSendParams(sessionId: "s", text: "continue")
        message.target = LocalModelDefault(provider: provider.id, model: try XCTUnwrap(provider.models.first).id)
        let target = try encode(message)["target"] as? [String: String]
        XCTAssertEqual(target, ["provider": "agent:opencode", "model": "deepseek/chat"])
    }

    func testUsageAveragesCountEachAgentOncePerLimitAndSkipOtherQuotas() throws {
        let agents = try decode([AgentUsage].self, """
        [{"id":"codex","name":"Codex","status":"ok","account":"default","accounts":["default"],
          "windows":[{"label":"5h","used":0},{"label":"7d","used":80}]},
         {"id":"opencode","name":"OpenCode","status":"ok","account":"default","accounts":["default"],
          "windows":[{"label":"5h","used":40},{"label":"30d","used":100}]},
         {"id":"copilot","name":"Copilot","status":"ok","account":"default","accounts":["default"],
          "windows":[{"label":"AI","used":100}]}]
        """)
        let average = AgentUsage.averages(agents)
        XCTAssertEqual(average.short ?? -1, 0.2, accuracy: 0.0001)
        XCTAssertEqual(average.week ?? -1, 0.9, accuracy: 0.0001)
        XCTAssertNil(AgentUsage.averages([]).short)
        // The longer limit is the outer ring.
        XCTAssertEqual(agents[0].rings, [0.8, 0])
    }

    func testUsageOffersSignInOnlyWhereItCouldHelp() throws {
        func agent(_ id: String, _ status: String, windows: String = "[]") throws -> AgentUsage {
            try decode(AgentUsage.self, #"{"id":"\#(id)","name":"","status":"\#(status)","account":"default","accounts":["default"],"windows":\#(windows)}"#)
        }
        XCTAssertEqual(try agent("opencode", "no_plan").login, .opencode)
        XCTAssertEqual(try agent("codebuddy", "unavailable").login, .codebuddy)
        XCTAssertNil(try agent("codebuddy", "ok", windows: #"[{"label":"credits","used":0.14,"left":2097.01,"total":2100}]"#).login)
        // Under the message field it is offered only when nothing can be sent without it.
        for (status, required) in ["ok": false, "unavailable": false, "rate_limited": false,
                                   "no_credentials": true, "denied": true, "not_installed": true] {
            XCTAssertEqual(try agent("codebuddy", status).requiresSignIn, required, status)
        }
        XCTAssertEqual(try agent("claude", "not_installed").login, .claude)
        XCTAssertNil(try agent("opencode", "signed_in").login)
        XCTAssertEqual(try agent("claude", "unavailable").login, .claude)
        XCTAssertTrue(try agent("claude", "rate_limited").needsNewLogin)
        XCTAssertFalse(try agent("claude", "no_credentials").needsNewLogin)
        let earlier = try agent("claude", "rate_limited", windows: #"[{"label":"5h","used":8}]"#)
        XCTAssertNil(earlier.login)
        XCTAssertTrue(earlier.isStale)
    }

    func testAntigravityShowsEachGroupOfModels() throws {
        func agent(_ windows: String) throws -> AgentUsage {
            try decode(AgentUsage.self, #"{"id":"antigravity","name":"A","status":"ok","account":"default","accounts":["default"],"windows":[\#(windows)]}"#)
        }
        let gemini = #"{"label":"5h","group":"Gemini","used":10},{"label":"7d","group":"Gemini","used":40}"#
        let paid = try agent(gemini + #",{"label":"7d","group":"Claude and GPT","used":100}"#)
        XCTAssertEqual(paid.rings, [0.4, 0.1])
        XCTAssertEqual(paid.groupLines.count, 2)
        XCTAssertTrue(paid.groupLines[1].hasPrefix("Claude and GPT: 7d "))
        XCTAssertEqual(try agent(gemini).groupLines, [])
    }

    /// A shell must accept the command, and it installs only when the agent is missing.
    func testInstallCommandsAreValidShell() throws {
        for login in [ProviderLogin.codex, .claude, .copilot, .opencode, .codebuddy, .antigravity, .dsh, .mcode, .zcode] {
            // Signing in repairs what npm can leave broken; the rest is installed only when asked.
            XCTAssertEqual(login.command().contains("--version"), login.repairs)
            XCTAssertFalse(ProviderLogin.codebuddy.command().contains("curl"))
            let command = login.command(installing: true)
            if login == .zcode {
                // Only an app: its page is opened, nothing is installed from here.
                XCTAssertTrue(command.contains("open -a ZCode") && command.contains("open https://zcode.z.ai"))
            } else {
                XCTAssertTrue(command.contains("command -v \(login == .antigravity ? "agy" : login.rawValue)"))
                XCTAssertTrue(command.contains(login == .dsh ? "npm install -g @deepseek-ai/dsh" : "curl -fsSL https://"))
            }
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-n", "-c", command]
            try shell.run()
            shell.waitUntilExit()
            XCTAssertEqual(shell.terminationStatus, 0, login.rawValue)
        }
    }

    /// Codex may exist only inside the ChatGPT app: the sign-in runs the copy the daemon found.
    func testSignInRunsTheCommandTheDaemonFound() throws {
        let agent = try decode(AgentUsage.self, #"{"id":"codex","name":"","status":"no_credentials","account":"default","accounts":["default"],"windows":[],"command_dir":"/x y"}"#)
        XCTAssertEqual(agent.commandDir, "/x y")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("it's \(UUID().uuidString) $HOME")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = folder.appendingPathComponent("codex")
        try "#!/bin/sh\necho \"found $1\"\n".write(to: codex, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        // A broken copy the user's own PATH finds first.
        let broken = folder.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "#!/bin/sh\necho broken\nexit 1\n".write(to: broken.appendingPathComponent("codex"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.appendingPathComponent("codex").path)
        for installing in [false, true] {
            let shell = Process(), output = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-f", "-c", ProviderLogin.codex.command(installing: installing, foundIn: folder.path)]
            shell.environment = ["PATH": broken.path + ":/usr/bin:/bin"]
            shell.standardOutput = output
            try shell.run()
            shell.waitUntilExit()
            XCTAssertEqual(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "found login\n")
        }

        // Only the broken copy, also when the daemon took it for a good one: it is replaced, and the new one signs in. `curl` stands in for
        // the download and hands over a script that installs a working copy.
        let home = folder.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try """
        #!/bin/sh
        echo 'mkdir -p "$HOME/.local/bin"; cp "$NEW_CODEX" "$HOME/.local/bin/codex"'
        """.write(to: broken.appendingPathComponent("curl"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.appendingPathComponent("curl").path)
        for command in [ProviderLogin.codex.command(foundIn: broken.path), ProviderLogin.codex.command(installing: true),
                        ProviderLogin.codex.command(reinstalling: true)] {
            try? FileManager.default.removeItem(at: home.appendingPathComponent(".local"))
            let shell = Process(), output = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-f", "-c", command]
            shell.environment = ["PATH": broken.path + ":/usr/bin:/bin", "HOME": home.path, "NEW_CODEX": codex.path]
            shell.standardOutput = output
            try shell.run()
            shell.waitUntilExit()
            let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertTrue(printed.hasSuffix("found login\n"), printed)
            XCTAssertFalse(printed.contains("broken\n"), printed)
        }
    }

    /// The terminal reports how its command ended and what it said, which decides about a repair.
    @MainActor
    func testASignInThatCannotStartIsRecognised() async throws {
        let terminal = LocalTerminal(cwd: NSTemporaryDirectory(), command: "echo 'Error: spawn /x/codex ENOENT'; exit 1")
        defer { terminal.close() }
        let ended = expectation(description: "ended")
        terminal.onExit = { XCTAssertFalse($0); ended.fulfill() }
        await fulfillment(of: [ended], timeout: 20)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(ProviderLogin.couldNotStart(terminal.text), terminal.text)
        XCTAssertFalse(ProviderLogin.couldNotStart("Error logging in: login was cancelled"))
    }

    /// Models that cannot answer are not offered: the picker shows a sign-in for their agent.
    func testModelsOfASignedOutAgentAreHeldBack() throws {
        func usage(_ id: String, _ status: String) throws -> [AgentUsage] {
            [try decode(AgentUsage.self, #"{"id":"\#(id)","name":"","status":"\#(status)","account":"default","accounts":["default"],"windows":[]}"#)]
        }
        let bare = LocalModelProvider(id: "agent:codex", name: "Codex", kind: .agent, models: [LocalModelInfo(id: "default", name: "Default")])
        let full = LocalModelProvider(id: "agent:codex", name: "Codex", kind: .agent, models: bare.models + [LocalModelInfo(id: "gpt", name: "GPT")])
        XCTAssertNotNil(AgentUsage.signedOut(bare, in: try usage("codex", "no_credentials")))
        XCTAssertNotNil(AgentUsage.signedOut(full, in: try usage("codex", "no_credentials")))
        XCTAssertNotNil(AgentUsage.signedOut(bare, in: try usage("codex", "denied")))
        XCTAssertNil(AgentUsage.signedOut(full, in: try usage("codex", "denied")), "it renews its own login")
        // Codex listing no models is a reason to sign in again, even when its usage reads fine.
        for status in ["ok", "signed_in", "unavailable", "rate_limited"] {
            XCTAssertNotNil(AgentUsage.signedOut(bare, in: try usage("codex", status)), status)
            XCTAssertNil(AgentUsage.signedOut(full, in: try usage("codex", status)), status)
        }
        XCTAssertNil(AgentUsage.signedOut(bare, in: try usage("claude", "no_credentials")))
        XCTAssertNil(AgentUsage.signedOut(LocalModelProvider(id: nil, name: "PAI", kind: .pai), in: try usage("codex", "no_credentials")))
    }

    @MainActor
    func testTheGuideMovesOnAsPermissionsAreTurnedOn() {
        let guide = SystemAccessGuide(granted: [], requested: [.accessibility])
        var raised = 0
        guide.onGranted = { raised += 1 }
        XCTAssertEqual(guide.current, .accessibility)
        guide.update(missing: [.accessibility, .fullDiskAccess])
        XCTAssertEqual(raised, 0)
        guide.update(missing: [.fullDiskAccess])
        XCTAssertEqual(guide.current, .fullDiskAccess)
        XCTAssertEqual(raised, 1, "back in front when the switch it waited for is on")
        XCTAssertFalse(guide.isComplete)
        guide.update(missing: [])
        XCTAssertTrue(guide.isComplete)
        XCTAssertNil(guide.current)
    }

    /// The sidebar's popover lists what is on this Mac; the rest is in Settings.
    @MainActor
    func testTheUsageCardLeavesOutAgentsThatAreNotInstalled() throws {
        func agent(_ id: String, _ status: String) throws -> AgentUsage {
            try decode(AgentUsage.self, #"{"id":"\#(id)","name":"","status":"\#(status)","account":"default","accounts":["default"],"windows":[]}"#)
        }
        let agents = try [agent("codex", "ok"), agent("claude", "not_installed"), agent("copilot", "no_credentials"), agent("opencode", "not_installed")]
        XCTAssertEqual(LocalUsageCard.tiles(agents).map(\.id), ["codex"])
        XCTAssertEqual(LocalUsageCard.rows(agents).map(\.id), ["copilot"], "signed out is still installed")
    }

    func testALittleUsageDoesNotReadAsNone() {
        XCTAssertEqual(AgentUsage.percent(0.0014), "<1%")
        XCTAssertEqual(AgentUsage.percent(0), 0.formatted(.percent))
        XCTAssertEqual(AgentUsage.percent(nil), "—")
    }

    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        suiteName = "NewSessionOptionsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: LocalFrameEncoder.makeEncoder().encode(value)) as? [String: Any] ?? [:]
    }

    // MARK: Permission modes

    func testVoiceBypassIsOptInAndLeavesOrdinarySessionsAlone() {
        let memory = PermissionPresetMemory(defaults: defaults)
        _ = memory.choose(.readOnly, forNewSession: true)
        XCTAssertEqual(VoiceSession.initialPreset(memory: memory) { false }, .ask)
        XCTAssertFalse(memory.bypassAccepted)
        XCTAssertEqual(VoiceSession.initialPreset(memory: memory) { true }, .fullAccess)
        XCTAssertTrue(memory.bypassAccepted)
        XCTAssertEqual(memory.defaultPreset, .readOnly)
        XCTAssertEqual(VoiceSession.initialPreset(memory: memory) { XCTFail("Already accepted"); return false }, .fullAccess)
    }

    func testBypassIsConfirmedOnceThenBecomesTheDefault() {
        let memory = PermissionPresetMemory(defaults: defaults)
        XCTAssertFalse(memory.bypassAccepted)
        XCTAssertEqual(memory.defaultPreset, .ask)

        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: true), .confirmBypass)
        XCTAssertEqual(memory.defaultPreset, .ask, "an unconfirmed pick changes nothing")
        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: false), .confirmBypass, "a session's composer asks too")

        memory.confirmBypass()
        XCTAssertTrue(memory.bypassAccepted)
        XCTAssertEqual(defaults.bool(forKey: "localWorkbench.bypassPermissionsAccepted"), true)
        XCTAssertEqual(memory.defaultPreset, .fullAccess, "new sessions start in Bypass from then on")
        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: false), .apply(.fullAccess), "never asked again")

        XCTAssertEqual(memory.choose(.acceptEdits, forNewSession: true), .apply(.acceptEdits))
        XCTAssertEqual(memory.defaultPreset, .acceptEdits, "the last explicit pick for a new session is the default")
        XCTAssertEqual(memory.choose(.readOnly, forNewSession: false), .apply(.readOnly))
        XCTAssertEqual(memory.defaultPreset, .acceptEdits, "a running session's pick is not")
        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: true), .apply(.fullAccess))
        XCTAssertEqual(memory.defaultPreset, .fullAccess)
    }

    func testBypassAnnouncesItselfAndOffersSystemAccessUntilGranted() {
        let memory = PermissionPresetMemory(defaults: defaults)
        var posts = 0
        let observer = NotificationCenter.default.addObserver(forName: PermissionPresetMemory.bypassChosen, object: nil, queue: nil) { _ in posts += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: false), .confirmBypass)
        XCTAssertEqual(posts, 0, "nothing is in effect before the confirmation")
        memory.confirmBypass()
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(memory.choose(.acceptEdits, forNewSession: false), .apply(.acceptEdits))
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(memory.choose(.fullAccess, forNewSession: false), .apply(.fullAccess))
        XCTAssertEqual(posts, 2, "a later switch back announces itself too")

        #if os(macOS)
        // Offered as long as something is missing, until the user mutes it, and never in a test host.
        XCTAssertFalse(BypassSystemAccess.shouldOffer(memory: memory, isTestHost: true, missing: [.fullDiskAccess]))
        XCTAssertFalse(BypassSystemAccess.shouldOffer(memory: memory, isTestHost: false, missing: []))
        XCTAssertTrue(BypassSystemAccess.shouldOffer(memory: memory, isTestHost: false, missing: [.accessibility]))
        memory.systemAccessOffered = true
        XCTAssertTrue(BypassSystemAccess.shouldOffer(memory: memory, isTestHost: false, missing: [.accessibility]), "closing it did not grant it")
        memory.systemAccessMuted = true
        XCTAssertFalse(BypassSystemAccess.shouldOffer(memory: memory, isTestHost: false, missing: [.accessibility]))
        // A home without any of the probed files reads as no access, not as a crash.
        XCTAssertFalse(BypassSystemPermission.hasFullDiskAccess(home: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        #endif
    }

    func testStoredBypassWithoutAcceptanceFallsBackToAsk() {
        defaults.set("full_access", forKey: PermissionPresetMemory.defaultPresetKey)
        XCTAssertEqual(PermissionPresetMemory(defaults: defaults).defaultPreset, .ask)
        defaults.set("bogus", forKey: PermissionPresetMemory.defaultPresetKey)
        XCTAssertEqual(PermissionPresetMemory(defaults: defaults).defaultPreset, .ask)
    }

    func testCycleSkipsBypassUntilAccepted() {
        XCTAssertEqual(LocalPermissionPreset.offered, [.readOnly, .ask, .acceptEdits, .fullAccess])
        XCTAssertEqual(LocalPermissionPreset.ask.next(bypassAllowed: false), .acceptEdits)
        XCTAssertEqual(LocalPermissionPreset.acceptEdits.next(bypassAllowed: false), .readOnly)
        XCTAssertEqual(LocalPermissionPreset.acceptEdits.next(bypassAllowed: true), .fullAccess)
        XCTAssertEqual(LocalPermissionPreset.fullAccess.next(bypassAllowed: true), .readOnly)
        XCTAssertEqual(LocalPermissionPreset.readOnly.next(bypassAllowed: true), .ask)
        XCTAssertEqual(LocalPermissionPreset.fullAccess.next(bypassAllowed: false), .ask, "not in the cycle: back to Ask")
        XCTAssertEqual(LocalPermissionPreset.unknown.next(bypassAllowed: true), .ask)
    }

    // MARK: Model choice

    private let catalog = LocalModelsListResult(providers: [
        LocalModelProvider(id: nil, name: "D1V PAI", kind: .pai, models: [
            LocalModelInfo(id: "kimi-k2.6", supportsEffort: true), LocalModelInfo(id: "d1v-coder"),
        ]),
        LocalModelProvider(id: "openrouter", name: "OpenRouter", models: [
            LocalModelInfo(id: "gpt-5.1", supportsEffort: true), LocalModelInfo(id: "qwen3-coder"),
        ]),
        LocalModelProvider(id: "anthropic", name: "Anthropic", available: false, reason: "no key", models: [
            LocalModelInfo(id: "sonnet", supportsEffort: true),
        ]),
    ], default: LocalModelDefault(provider: nil, model: "kimi-k2.6"))

    func testInitialChoiceIsTheDaemonDefaultWithMediumEffort() {
        let memory = ModelChoiceMemory(defaults: defaults)
        XCTAssertEqual(memory.initialChoice(in: catalog), LocalModelChoice(provider: nil, model: "kimi-k2.6", effort: .medium))
    }

    func testRemembersTheLastChoicePerProvider() {
        let memory = ModelChoiceMemory(defaults: defaults)
        memory.remember(LocalModelChoice(provider: nil, model: "kimi-k2.6", effort: .high))
        memory.remember(LocalModelChoice(provider: "openrouter", model: "qwen3-coder"))
        XCTAssertEqual(memory.lastProvider, "openrouter")
        XCTAssertEqual(memory.initialChoice(in: catalog), LocalModelChoice(provider: "openrouter", model: "qwen3-coder", effort: nil))

        // Back on PAI, its own last model and effort come back.
        let pai = catalog.providers[0]
        XCTAssertEqual(memory.choice(in: pai, catalog: catalog), LocalModelChoice(provider: nil, model: "kimi-k2.6", effort: .high))
        // Picking a model keeps the current effort when it has one, drops it when it has none.
        XCTAssertEqual(memory.pick(pai.models[0], of: pai, current: .low), LocalModelChoice(provider: nil, model: "kimi-k2.6", effort: .low))
        XCTAssertEqual(memory.pick(pai.models[1], of: pai, current: .low), LocalModelChoice(provider: nil, model: "d1v-coder", effort: nil))
        let router = catalog.providers[1]
        XCTAssertEqual(memory.pick(router.models[0], of: router, current: nil).effort, .medium)
    }

    func testUnavailableOrVanishedMemoryFallsBack() {
        let memory = ModelChoiceMemory(defaults: defaults)
        memory.remember(LocalModelChoice(provider: "anthropic", model: "sonnet", effort: .low))
        XCTAssertEqual(memory.initialChoice(in: catalog)?.model, "kimi-k2.6", "an unavailable provider is not restored")
        memory.remember(LocalModelChoice(provider: "openrouter", model: "gone"))
        XCTAssertEqual(memory.initialChoice(in: catalog), LocalModelChoice(provider: "openrouter", model: "gpt-5.1", effort: .medium),
                       "a model no longer listed falls back to the provider's first")

        // Nothing usable at all: the default is kept so the page can say why.
        let dead = LocalModelsListResult(providers: [LocalModelProvider(id: nil, name: "D1V PAI", kind: .pai, available: false, models: [])],
                                         default: LocalModelDefault(provider: nil, model: "kimi-k2.6"))
        XCTAssertEqual(ModelChoiceMemory(defaults: UserDefaults(suiteName: suiteName + ".2")!).initialChoice(in: dead),
                       LocalModelChoice(provider: nil, model: "kimi-k2.6"))
        UserDefaults().removePersistentDomain(forName: suiteName + ".2")
    }

    func testOnlyDefaultPAIModelReadsAsADegradedCatalogue() {
        let degraded = LocalModelsListResult(providers: [
            LocalModelProvider(id: nil, name: "PAI", kind: .pai, models: [LocalModelInfo(id: "kimi-k2.6")]),
        ], default: nil)
        XCTAssertTrue(degraded.isPAIDefaultOnly)
        XCTAssertFalse(catalog.isPAIDefaultOnly)
        let unavailable = LocalModelsListResult(providers: [
            LocalModelProvider(id: nil, name: "PAI", kind: .pai, available: false, models: [LocalModelInfo(id: "kimi-k2.6")]),
        ], default: nil)
        XCTAssertFalse(unavailable.isPAIDefaultOnly, "not signed in: nothing to retry until the account sets PAI up")
    }

    // MARK: Folders

    private func session(_ id: String, folder: String, updated: LocalMillis, branch: String? = "main") -> LocalSessionInfo {
        LocalSessionInfo(id: id, title: id, cwd: folder, state: .idle, model: "m", color: 0, lastSeq: 0, createdAt: 0, updatedAt: updated,
                         projectRoot: folder, branch: branch)
    }

    func testRecentFoldersAreNewestFirstWithoutDuplicates() {
        let sessions = [session("a", folder: "/code/old", updated: 1), session("b", folder: "/code/new", updated: 9),
                        session("c", folder: "/code/shop", updated: 5)]
        let recents = NewSessionFolders.recents(stored: ["/code/shop/", "/code/gone", "/code/docs"], sessions: sessions, limit: 4) {
            $0 != "/code/gone"
        }
        XCTAssertEqual(recents, ["/code/shop", "/code/docs", "/code/new", "/code/old"])
    }

    func testInitialFolder() {
        let sessions = [session("a", folder: "/a", updated: 1), session("b", folder: "/b", updated: 9)]
        XCTAssertEqual(NewSessionFolders.initial(requested: "/r/", lastUsed: "/l", selectedSession: sessions[0], sessions: sessions), "/r")
        XCTAssertEqual(NewSessionFolders.initial(requested: nil, lastUsed: "/l", selectedSession: sessions[0], sessions: sessions), "/l")
        XCTAssertEqual(NewSessionFolders.initial(requested: nil, lastUsed: nil, selectedSession: sessions[0], sessions: sessions), "/a")
        XCTAssertEqual(NewSessionFolders.initial(requested: nil, lastUsed: nil, selectedSession: nil, sessions: sessions), "/b")
        XCTAssertNil(NewSessionFolders.initial(requested: nil, lastUsed: nil, selectedSession: nil, sessions: []))
    }

    func testGitRepositoryDetection() {
        let files: Set<String> = ["/code/shop/.git"]
        XCTAssertTrue(NewSessionFolders.isGitRepository("/code/shop", fileExists: files.contains))
        XCTAssertTrue(NewSessionFolders.isGitRepository("/code/shop/packages/web", fileExists: files.contains), "inside a repository")
        XCTAssertFalse(NewSessionFolders.isGitRepository("/code/notes", fileExists: files.contains))
        XCTAssertTrue(NewSessionFolders.isGitRepository("/code/notes", sessions: [session("a", folder: "/code/notes", updated: 0)],
                                                        fileExists: { _ in false }), "a session there reports a branch")
        XCTAssertFalse(NewSessionFolders.isGitRepository("/code/notes", sessions: [session("a", folder: "/code/notes", updated: 0, branch: nil)],
                                                         fileExists: { _ in false }))
    }

    // MARK: Send

    private let pai = LocalModelProvider(id: nil, name: "D1V PAI", kind: .pai, models: [LocalModelInfo(id: "kimi")])

    func testWhySendIsDisabled() {
        var state = NewSessionDraftState(isConnected: true, folder: "/code/shop", text: "Fix it",
                                         env: LocalEnvStatus(envFile: true, projectId: "p1", hasPaiKey: true), provider: pai)
        XCTAssertNil(state.blocker)

        state.text = "  \n"
        XCTAssertEqual(state.blocker, .emptyText)
        state.text = "Fix it"
        state.worktree = true
        XCTAssertEqual(state.blocker, .worktreeNeedsGit)
        state.isGitRepository = true
        XCTAssertNil(state.blocker)

        state.env = LocalEnvStatus(envFile: false)
        XCTAssertEqual(state.blocker, .noEnvironment, "no environment and no profile")
        state.provider = LocalModelProvider(id: "openrouter", name: "OpenRouter", models: [LocalModelInfo(id: "x")])
        XCTAssertNil(state.blocker, "a provider profile needs no environment")
        state.provider = LocalModelProvider(id: "anthropic", name: "Anthropic", available: false, reason: "no key")
        XCTAssertEqual(state.blocker, .providerUnavailable(name: "Anthropic", reason: "no key"))

        // An older daemon: no model list, environment unknown.
        state.provider = nil
        state.env = nil
        XCTAssertNil(state.blocker)
        state.env = LocalEnvStatus(envFile: true, hasPaiKey: false)
        XCTAssertEqual(state.blocker, .noEnvironment)

        state.folder = nil
        XCTAssertEqual(state.blocker, .noFolder)
        state.isConnected = false
        XCTAssertEqual(state.blocker, .notConnected)
        state.isSending = true
        XCTAssertEqual(state.blocker, .sending)
        XCTAssertFalse(NewSessionBlocker.noEnvironment.message.isEmpty)
    }

    // MARK: Environment

    func testMergePreviewListsKeyNames() {
        let existing = ["PUBLIC_URL", "D1V_PAI_API_KEY", "DATABASE_URL"]
        let incoming = ["D1V_PROJECT_ID", "D1V_PAI_API_KEY", "DATABASE_URL", "D1V_PROJECT_ID"]
        XCTAssertEqual(EnvMergePreview.make(existing: existing, incoming: incoming, mode: .fill),
                       EnvMergePreview(added: ["D1V_PROJECT_ID"], replaced: [], kept: existing))
        XCTAssertEqual(EnvMergePreview.make(existing: existing, incoming: incoming, mode: .replace),
                       EnvMergePreview(added: ["D1V_PROJECT_ID"], replaced: ["D1V_PAI_API_KEY", "DATABASE_URL"], kept: ["PUBLIC_URL"]))
        XCTAssertEqual(EnvMergePreview.make(existing: [], incoming: ["A"], mode: .fill), EnvMergePreview(added: ["A"]))
    }

    func testCloudVariablesCarryTheProjectIdAndNeverPrintValues() {
        let variables = CloudEnvironmentVariables.variables(fromExport: "# dev\nD1V_PAI_API_KEY=sk-secret\nexport DATABASE_URL=\"postgres://x\"\nD1V_PAI_API_KEY=sk-newer\n",
                                                            projectId: "p1")
        XCTAssertEqual(variables.map(\.key), ["D1V_PAI_API_KEY", "DATABASE_URL", "D1V_PROJECT_ID"])
        XCTAssertEqual(variables[0].value, "sk-newer")
        XCTAssertEqual(variables[2].value, "p1")
        let already = CloudEnvironmentVariables.variables([LocalEnvMergeVariable(key: "D1V_PROJECT_ID", value: "p0")], projectId: "p1")
        XCTAssertEqual(already, [LocalEnvMergeVariable(key: "D1V_PROJECT_ID", value: "p0")], "the export's own id wins")

        let printed = "\(variables[0]) \(String(describing: variables)) \(String(reflecting: variables[0]))"
        XCTAssertFalse(printed.contains("sk-newer"))
        XCTAssertTrue(printed.contains("D1V_PAI_API_KEY"))
    }

    func testDevEnvironmentServicesMatchTheDashboard() throws {
        XCTAssertEqual(DevEnvironmentService.allCases.map(\.rawValue), ["newapi", "storage", "pay", "database", "resend", "d1v_login"])
        XCTAssertEqual(DevEnvironmentService.defaultSelection, Set(DevEnvironmentService.allCases), "all on, as on the dashboard")
        XCTAssertFalse(DevEnvironmentService.isValid([.d1vLogin]), "Sign in with d1v alone is not enough")
        XCTAssertTrue(DevEnvironmentService.isValid([.storage, .d1vLogin]))
        XCTAssertFalse(DevEnvironmentService.canDeselect(.storage, in: [.storage, .d1vLogin]), "the last core service stays on")
        XCTAssertTrue(DevEnvironmentService.canDeselect(.d1vLogin, in: [.storage, .d1vLogin]))

        let body = try encode(DevEnvironmentRequest(projectName: "  Shop env ", services: [.pai, .database]))
        XCTAssertEqual(body["project_name"] as? String, "Shop env")
        XCTAssertEqual(body["project_kind"] as? String, "dev_environment")
        XCTAssertEqual(body["template_repo"] as? String, "d1v-community/empty-only-env-template")
        XCTAssertEqual(body["wait_for_integrations"] as? Bool, true)
        XCTAssertEqual(body["auto_deploy_on_execute"] as? Bool, false)
        XCTAssertEqual(body["enable_newapi"] as? Bool, true)
        XCTAssertEqual(body["enable_database"] as? Bool, true)
        XCTAssertEqual(body["enable_pay"] as? Bool, false)
        XCTAssertEqual(body["enable_d1v_login"] as? Bool, false)
        XCTAssertNil(body["organization_id"])

        let result = try decode(DevEnvironmentResult.self, #"{"project":{"id":"p9","project_name":"Shop env"},"environment_variables":[{"key":"A","value":"1","integration":"newapi"}]}"#)
        XCTAssertEqual(result.project.id, "p9")
        XCTAssertEqual(result.environmentVariables.map(\.key), ["A"])
        XCTAssertTrue(try decode(DevEnvironmentResult.self, #"{"project":{"id":"p9","project_name":"x"}}"#).environmentVariables.isEmpty)
    }

    // MARK: Wire shapes

    func testSessionInfoFromOlderAndNewerDaemons() throws {
        let old = #"{"id":"s1","title":"T","cwd":"/x","state":"idle","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}"#
        let info = try decode(LocalSessionInfo.self, old)
        XCTAssertNil(info.effort)
        XCTAssertFalse(info.worktree)

        let new = #"{"id":"s1","title":"T","cwd":"/x/.d1v/worktrees/s1","state":"idle","preset":"full_access","engine":"native","model":"kimi","color":4,"last_seq":0,"created_at":1,"updated_at":2,"effort":"high","worktree":true}"#
        let newer = try decode(LocalSessionInfo.self, new)
        XCTAssertEqual(newer.effort, .high)
        XCTAssertTrue(newer.worktree)
        XCTAssertEqual(newer.preset, .fullAccess)
        XCTAssertEqual(try decode(LocalSessionInfo.self, new.replacingOccurrences(of: #""high""#, with: "null")).effort, nil)
        XCTAssertEqual(try decode(LocalSessionInfo.self, new.replacingOccurrences(of: #""high""#, with: #""max""#)).effort, .unknown)
    }

    func testCreateAndUpdateParamsLeaveNewFieldsOutUnlessSet() throws {
        let plain = try encode(LocalSessionsCreateParams(cwd: "/x"))
        XCTAssertNil(plain["effort"])
        XCTAssertNil(plain["worktree"], "an older daemon reads the same request as before")
        let full = try encode(LocalSessionsCreateParams(cwd: "/x", preset: .fullAccess, provider: "openrouter", model: "gpt", effort: .low, worktree: true))
        XCTAssertEqual(full["effort"] as? String, "low")
        XCTAssertEqual(full["worktree"] as? Bool, true)
        XCTAssertEqual(full["preset"] as? String, "full_access")

        let update = try encode(LocalSessionsUpdateParams(sessionId: "s1", provider: "", model: "kimi", effort: .high))
        XCTAssertEqual(update["provider"] as? String, "", "an empty provider switches back to PAI")
        XCTAssertEqual(update["effort"] as? String, "high")
        XCTAssertNil(try encode(LocalSessionsUpdateParams(sessionId: "s1", preset: .ask))["effort"])
    }

    func testModelsListShapes() throws {
        let json = #"""
        {"providers":[
          {"id":null,"name":"D1V PAI","kind":"pai","available":false,"reason":"no .env","protocol":"chat","models":[{"id":"kimi-k2.6","name":null,"supports_effort":true}]},
          {"id":"or","name":"OpenRouter","kind":"profile","available":true,"reason":null,"protocol":"responses","models":[{"id":"gpt"}]},
          {"id":"x","name":"X","kind":"future","protocol":"grpc"}
        ],"default":{"provider":"or","model":"gpt"}}
        """#
        let result = try decode(LocalModelsListResult.self, json)
        XCTAssertEqual(result.providers.count, 3)
        XCTAssertTrue(result.providers[0].isPAI)
        XCTAssertEqual(result.providers[0].kind, .pai)
        XCTAssertFalse(result.providers[0].available)
        XCTAssertEqual(result.providers[0].reason, "no .env")
        XCTAssertEqual(result.providers[0].models[0].displayName, "kimi-k2.6")
        XCTAssertTrue(result.providers[0].models[0].supportsEffort)
        XCTAssertFalse(result.providers[1].models[0].supportsEffort, "supports_effort defaults to false")
        XCTAssertEqual(result.providers[1].protocol, .responses)
        XCTAssertEqual(result.providers[2].kind, .unknown)
        XCTAssertEqual(result.providers[2].protocol, .unknown)
        XCTAssertTrue(result.providers[2].available && result.providers[2].models.isEmpty)
        XCTAssertEqual(result.default, LocalModelDefault(provider: "or", model: "gpt"))
        XCTAssertEqual(result.provider("or")?.name, "OpenRouter")
        XCTAssertNil(try decode(LocalModelsListResult.self, "{}").default)

        let params = try encode(LocalModelsListParams(cwd: "/code"))
        XCTAssertEqual(params["cwd"] as? String, "/code")
    }

    func testEnvShapes() throws {
        let status = try decode(LocalEnvStatus.self, #"{"env_file":true,"project_id":"p1","has_pai_key":true,"keys":["A","B"]}"#)
        XCTAssertEqual(status, LocalEnvStatus(envFile: true, projectId: "p1", hasPaiKey: true, keys: ["A", "B"]))
        XCTAssertTrue(status.isBound)
        let empty = try decode(LocalEnvStatus.self, #"{"env_file":false}"#)
        XCTAssertFalse(empty.isBound || empty.hasPaiKey)
        XCTAssertTrue(empty.keys.isEmpty)

        let merge = try encode(LocalEnvMergeParams(cwd: "/x", variables: [LocalEnvMergeVariable(key: "K", value: "v")], mode: .replace))
        XCTAssertEqual(merge["mode"] as? String, "replace")
        XCTAssertEqual((merge["variables"] as? [[String: String]])?.first, ["key": "K", "value": "v"])
        XCTAssertEqual(try decode(LocalEnvMergeResult.self, #"{"added":["K"],"replaced":[],"kept":["A"]}"#),
                       LocalEnvMergeResult(added: ["K"], replaced: [], kept: ["A"]))
        XCTAssertEqual(try decode(LocalEnvMergeResult.self, #"{"added":["K"]}"#), LocalEnvMergeResult(added: ["K"]))
    }

    func testArchiveResultShapes() throws {
        XCTAssertEqual(try LocalResult<LocalArchiveResult>.decode(Data(#"{"jsonrpc":"2.0","id":1,"result":{"id":"s1","worktree_kept":true,"path":"/w","reason":"it has uncommitted changes"}}"#.utf8)),
                       LocalArchiveResult(worktreeKept: true, path: "/w", reason: "it has uncommitted changes"))
        let session = #"{"id":"s1","title":"T","cwd":"/x","state":"archived","preset":"ask","engine":"native","model":"m","color":4,"last_seq":0,"created_at":1,"updated_at":2}"#
        XCTAssertEqual(try LocalResult<LocalArchiveResult>.decode(Data(#"{"jsonrpc":"2.0","id":1,"result":\#(session)}"#.utf8)),
                       LocalArchiveResult(), "an older daemon returns the session")
        XCTAssertEqual(try decode(LocalArchiveResult.self, "[]"), LocalArchiveResult())
    }

    func testMethodNotFoundIsRecognised() {
        XCTAssertTrue(LocalClientError.rpc(LocalRPCError(code: .methodNotFound, message: "models.list")).isMethodNotFound)
        XCTAssertFalse(LocalClientError.rpc(LocalRPCError(code: .invalidParams, message: "")).isMethodNotFound)
        XCTAssertFalse(LocalClientError.timedOut(method: "x").isMethodNotFound)
    }
}

/// The new methods against the scripted demo daemon.
@MainActor
final class NewSessionDemoDaemonTests: XCTestCase {
    private func makeStore() async -> LocalAgentStore {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        return store
    }

    func testEnvironmentAndModelsPerFolder() async throws {
        let store = await makeStore()
        let shop = try await store.envStatus(cwd: "/Users/avery/code/bloom-shop")
        XCTAssertTrue(shop.isBound && shop.hasPaiKey)
        XCTAssertEqual(shop.projectId, "demo-1")
        let docs = try await store.envStatus(cwd: "/Users/avery/code/bloom-docs")
        XCTAssertTrue(docs.envFile)
        XCTAssertFalse(docs.isBound || docs.hasPaiKey)
        let elsewhere = try await store.envStatus(cwd: "/tmp/elsewhere")
        XCTAssertFalse(elsewhere.envFile)

        let shopModels = try await store.listModels(cwd: "/Users/avery/code/bloom-shop")
        XCTAssertEqual(shopModels.providers.count, 3)
        XCTAssertEqual(shopModels.providers.filter { !$0.available }.map(\.name), ["Anthropic (work)"])
        XCTAssertEqual(shopModels.default?.model, "kimi-k2.6")
        let docsModels = try await store.listModels(cwd: "/Users/avery/code/bloom-docs")
        XCTAssertFalse(docsModels.providers[0].available, "PAI needs the folder's key")
        XCTAssertEqual(docsModels.default?.provider, "openrouter")

        let merged = try await store.mergeEnv(cwd: "/Users/avery/code/bloom-docs",
                                              variables: [LocalEnvMergeVariable(key: "D1V_PROJECT_ID", value: "demo-2"),
                                                          LocalEnvMergeVariable(key: "D1V_PAI_API_KEY", value: "sk"),
                                                          LocalEnvMergeVariable(key: "ALGOLIA_APP_ID", value: "new")], mode: .fill)
        XCTAssertEqual(merged.added, ["D1V_PROJECT_ID", "D1V_PAI_API_KEY"])
        XCTAssertEqual(merged.replaced, [])
        XCTAssertTrue(merged.kept.contains("ALGOLIA_APP_ID"))
        let bound = try await store.envStatus(cwd: "/Users/avery/code/bloom-docs")
        XCTAssertEqual(bound.projectId, "demo-2")
        XCTAssertTrue(bound.hasPaiKey)
    }

    func testStartingWithOptionsAndChangingThem() async throws {
        let store = await makeStore()
        do {
            try await store.startSession(LocalSessionsCreateParams(cwd: "/tmp/not-a-repo-\(UUID().uuidString)", worktree: true), text: "hi")
            XCTFail("a worktree outside a repository is refused")
        } catch {
            XCTAssertFalse(LocalAgentStore.message(for: error).isEmpty)
        }

        let session = try await store.startSession(
            LocalSessionsCreateParams(cwd: "/Users/avery/code/bloom-shop", preset: .acceptEdits, provider: "openrouter", model: "openai/gpt-5.1",
                                      effort: .high, worktree: true), text: "Add a gift card option")
        XCTAssertEqual(store.selectedSessionId, session.id)
        XCTAssertTrue(session.worktree)
        XCTAssertEqual(session.effort, .high)
        XCTAssertEqual(session.provider, "openrouter")
        XCTAssertEqual(session.preset, .acceptEdits)
        await eventually("the message was not sent") { store.transcript(for: session.id).items.count > 0 || store.session(session.id)?.lastSeq ?? 0 > 0 }

        store.setModel(LocalModelChoice(provider: nil, model: "kimi-k2.6", effort: .low), for: session.id)
        XCTAssertEqual(store.session(session.id)?.model, "kimi-k2.6", "applied at once")
        XCTAssertNil(store.session(session.id)?.provider)
        store.setPreset(.readOnly, for: session.id)
        XCTAssertEqual(store.session(session.id)?.preset, .readOnly)
        await eventually("the daemon did not take the change") {
            let current = store.session(session.id)
            return current?.effort == .low && current?.preset == .readOnly && current?.provider == nil
        }
    }

    func testFailedUpdateRollsBack() async throws {
        let store = await makeStore()
        store.setPreset(.readOnly, for: "ses_missing")
        XCTAssertNil(store.session("ses_missing"))
        // An update the daemon refuses (unknown session id on its side) is undone.
        var ghost = try XCTUnwrap(store.session("ses_docs"))
        ghost.id = "ses_ghost"
        store.directory.upsert(ghost)
        store.setPreset(.fullAccess, for: "ses_ghost")
        XCTAssertEqual(store.session("ses_ghost")?.preset, .fullAccess)
        await eventually("not rolled back") { store.session("ses_ghost")?.preset == .acceptEdits }
    }
}

/// The environment a folder's new session uses by default, the isolation warning, the project
/// list of "Choose Environment…" and the service search of the creation form.
@MainActor
final class NewSessionEnvironmentChoiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() {
        suiteName = "NewSessionEnvironmentChoiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDefaultChoiceFollowsTheFolder() {
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: LocalEnvStatus(envFile: true, projectId: "p1", hasPaiKey: true)), .folder)
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: LocalEnvStatus(envFile: true, projectId: "p1")), .folder, "bound")
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: LocalEnvStatus(envFile: true, hasPaiKey: true)), .folder, "PAI key")
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: LocalEnvStatus(envFile: false)), .createNew, "no .env")
        XCTAssertEqual(NewSessionEnvironment.defaultChoice(for: LocalEnvStatus(envFile: true, keys: ["PUBLIC_URL"])), .createNew,
                       "a .env that is not a D1V environment")
    }

    func testModelPicksTheDefaultAndKeepsTheUsersChoice() {
        let model = NewSessionModel(defaults: defaults)
        XCTAssertNil(model.environmentChoice, "unknown until the daemon says")

        model.update(env: LocalEnvStatus(envFile: true, projectId: "demo-1", hasPaiKey: true))
        XCTAssertEqual(model.environmentChoice, .folder)
        XCTAssertNil(model.environmentStep, "nothing to do before starting")
        XCTAssertNil(model.isolationWarning)

        model.update(env: LocalEnvStatus(envFile: false))
        XCTAssertEqual(model.environmentChoice, .createNew, "the folder's environment went away")
        XCTAssertEqual(model.environmentStep, .create)

        model.choose(.withoutEnvironment)
        model.update(env: LocalEnvStatus(envFile: false))
        XCTAssertEqual(model.environmentChoice, .withoutEnvironment, "an unchanged .env keeps the user's choice")

        model.update(env: nil)
        XCTAssertNil(model.environmentChoice, "an older daemon")
    }

    func testPickingAnExistingProjectForAFolderWithoutEnvironmentWarns() {
        let model = NewSessionModel(defaults: defaults)
        let shop = Project(id: "demo-1", name: "Bloom Florist")
        model.update(env: LocalEnvStatus(envFile: false))
        XCTAssertFalse(model.choose(shop), "recorded, not bound yet")
        XCTAssertEqual(model.environmentChoice, .existing(shop))
        XCTAssertEqual(model.isolationWarning, shop)
        XCTAssertEqual(model.environmentStep, .bind(shop))

        model.choose(.createNew)
        XCTAssertNil(model.isolationWarning, "switched back to a new environment")

        // Bound once kept: the folder now has its own environment.
        XCTAssertFalse(model.choose(shop))
        model.update(env: LocalEnvStatus(envFile: true, projectId: "demo-1", hasPaiKey: true))
        XCTAssertEqual(model.environmentChoice, .folder)
        XCTAssertNil(model.isolationWarning)

        // A folder with its own environment binds at once (the merge sheet asks), without a warning.
        XCTAssertTrue(model.choose(Project(id: "demo-2", name: "Trailhead")))
        XCTAssertEqual(model.environmentChoice, .folder)

        // An older daemon cannot say: bound at once, as before.
        model.update(env: nil)
        XCTAssertTrue(model.choose(shop))
    }

    func testChooseEnvironmentHidesDeviceProjectsAndSearches() {
        let projects = [
            Project(id: "d", name: "Avery's MacBook Pro", deviceTag: "mac-1234"),
            Project(id: "1", name: "Bloom Florist", summary: "Online shop for a florist"),
            Project(id: "2", name: "Trailhead", summary: "Hiking route planner"),
            Project(id: "3", name: "Café Ledger", summary: "Invoices", deviceTag: ""),
        ]
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "").map(\.id), ["1", "2", "3"], "device projects are hidden")
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "  ").map(\.id), ["1", "2", "3"])
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "bloom").map(\.id), ["1"])
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "HIKING").map(\.id), ["2"], "summary, any case")
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "cafe").map(\.id), ["3"], "diacritics ignored")
        XCTAssertEqual(NewSessionEnvironment.projects(projects, matching: "shop florist").map(\.id), ["1"], "every word")
        XCTAssertTrue(NewSessionEnvironment.projects(projects, matching: "macbook").isEmpty, "not even by search")
    }

    func testServiceSearch() {
        XCTAssertEqual(DevEnvironmentService.matching(""), DevEnvironmentService.allCases)
        XCTAssertEqual(DevEnvironmentService.matching("postgres"), [.database], "description")
        XCTAssertEqual(DevEnvironmentService.matching("STORAGE"), [.storage], "title, any case")
        XCTAssertEqual(DevEnvironmentService.matching("sign in"), [.emailLogin, .d1vLogin])
        XCTAssertEqual(DevEnvironmentService.matching("oauth d1v"), [.d1vLogin], "every word")
        XCTAssertTrue(DevEnvironmentService.matching("kubernetes").isEmpty)
    }
}

/// The New Session page's environment default against the demo daemon's folders.
@MainActor
final class NewSessionEnvironmentDemoTests: XCTestCase {
    func testFoldersWithAndWithoutEnvironment() async throws {
        let daemon = DemoLocalDaemon(stepDelay: 0.01, tickInterval: nil)
        let store = LocalAgentStore.scripted { daemon.connect() }
        store.connect(launchDaemon: false)
        await eventually("not connected") { store.connection.isConnected && store.sessions.count == 5 }
        let suite = "NewSessionEnvironmentDemoTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = NewSessionModel(defaults: defaults)

        await model.select(folder: "/Users/avery/code/bloom-shop", store: store)
        XCTAssertEqual(model.environmentChoice, .folder, "bound .env")
        await model.select(folder: "/Users/avery/code/bloom-cli", store: store)
        XCTAssertEqual(model.environmentChoice, .createNew, "no .env")
        XCTAssertEqual(model.env?.envFile, false)
        await model.select(folder: "/Users/avery/code/bloom-docs", store: store)
        XCTAssertEqual(model.environmentChoice, .createNew, ".env without a D1V environment")

        // The folder's PAI key is missing, but Send creates the environment first.
        await model.select(folder: "/Users/avery/code/bloom-cli", store: store)
        model.text = "Get it running"
        model.pick(LocalModelChoice(provider: nil, model: "kimi-k2.6"))
        XCTAssertEqual(model.draftState(isConnected: true).blocker, .noEnvironment)
        XCTAssertNil(model.sendBlocker(isConnected: true))
        let shop = Project(id: "demo-1", name: "Bloom Florist")
        model.choose(shop)
        XCTAssertNil(model.sendBlocker(isConnected: true), "binding writes the key too")
        XCTAssertEqual(model.isolationWarning, shop)
        model.choose(.withoutEnvironment)
        XCTAssertEqual(model.sendBlocker(isConnected: true), .noEnvironment, "nothing provides a key")
    }

    /// PAI marks free models in its list; older daemons and other providers send nothing.
    func testModelListCarriesTheFreeFlag() throws {
        let models = try JSONDecoder().decode([LocalModelInfo].self, from: Data(#"""
        [{"id":"a","free":true},{"id":"b","supports_effort":true},{"id":"c","free":false}]
        """#.utf8))
        XCTAssertEqual(models.map(\.free), [true, false, false])
    }
}
#endif
