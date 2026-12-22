#if os(macOS)
import AppKit
import Foundation

/// Offers the daemon the `computer_*` tools on its own connection (client `app-computer`), like
/// the on-device titler. The app holds the Accessibility and Screen Recording permissions, so
/// the tools run here rather than in the daemon.
///
/// Access is per app and per session: `computer_request_access` (approved by the user through
/// the daemon's approval, like any acting tool) grants it, and every other tool refuses an app
/// the session was not granted. Acting goes through `computer_act`, which is not read-only, so
/// read-only sessions cannot act and `ask` sessions ask first.
@MainActor
final class ComputerUseProvider {
    private var client: LocalClient?
    private var drain: Task<Void, Never>?

    static let driver = ComputerUseDriver()
    static let grants = ComputerUseGrants()

    var isRunning: Bool { client != nil }

    func update(enabled: Bool) {
        let shouldRun = enabled && LocalWorkbench.isAvailable
        if shouldRun, client == nil {
            start()
        } else if !shouldRun, let client {
            self.client = nil
            drain?.cancel()
            drain = nil
            ComputerUseActivityCenter.shared.endAll()
            Task { await client.stop() }
        }
    }

    private func start() {
        let socket = LocalDaemonPaths.socket().path
        let client = LocalClient(connector: { try await UnixSocketTransport.connect(path: socket) }, clientName: "app-computer")
        self.client = client
        drain = Task {
            await client.setProviderHandler { call in await ComputerUseProvider.answer(call) }
            try? await client.registerProvider(ComputerUseRules.registration)
            await client.start()
            // Session states drive the ✋ and the end of a run.
            for await note in client.notifications {
                switch note {
                case .sessionChanged(let session):
                    ComputerUseActivityCenter.shared.sessionChanged(session)
                    if session.state == .archived {
                        await ComputerUseProvider.grants.forget(session.id)
                        await ComputerUseProvider.driver.forget(session.id)
                    }
                case .connection(let state) where !state.isConnected:
                    ComputerUseActivityCenter.shared.endAll()
                default:
                    break
                }
            }
        }
    }

    // MARK: Calls

    nonisolated static func answer(_ call: LocalProviderCall) async -> LocalProviderResult {
        await ControlScope.$session.withValue(call.sessionId) { await handle(call) }
    }

    nonisolated private static func handle(_ call: LocalProviderCall) async -> LocalProviderResult {
        do {
            switch call.tool {
            case ComputerUseRules.listApps: return try await listApps(call)
            case ComputerUseRules.requestAccess: return try await requestAccess(call)
            case ComputerUseRules.snapshot: return try await snapshot(call)
            case ComputerUseRules.screenshot: return try await screenshot(call)
            case ComputerUseRules.act: return try await act(call)
            default: return LocalProviderResult(ok: false, output: "Unknown tool \(call.tool).")
            }
        } catch let error as ComputerUseError {
            return LocalProviderResult(ok: false, output: error.message)
        } catch {
            return LocalProviderResult(ok: false, output: "\(call.tool) failed: \(error.localizedDescription)")
        }
    }

    private static func listApps(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        var lines: [String] = []
        if !ComputerUseDriver.hasAccessibility {
            lines.append(ComputerUseDriver.accessibilityMissing)
            await reportMissing(.accessibility, call: call, appName: "")
        }
        let apps = await driver.runningApps()
        lines.append("Apps running on this Mac:")
        for app in apps {
            let access: String
            switch ComputerAppPolicy.of(bundleId: app.target.bundleId) {
            case .blocked(let reason): access = "not available: \(reason)"
            case .readOnly(let reason):
                access = await grants.allows(call.sessionId, app.target) ? "granted, read only (\(reason))" : "read only once granted (\(reason))"
            case .allowed:
                access = await grants.allows(call.sessionId, app.target) ? "granted" : "needs computer_request_access"
            }
            var line = "- \(app.target.name) (\(app.target.bundleId ?? "no bundle id")) — \(access)"
            if app.isActive { line += " — in front" }
            if app.isHidden { line += " — hidden" }
            if !app.windows.isEmpty {
                line += "\n  windows: " + app.windows.enumerated().map { "\($0.offset): “\($0.element)”" }.joined(separator: ", ")
            }
            lines.append(line)
        }
        lines.append("Apps that are installed but not running can be granted by name and started with computer_act action \"launch\".")
        return LocalProviderResult(ok: true, output: lines.joined(separator: "\n"))
    }

    private static func requestAccess(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        let names = call.arguments["apps"]?.arrayValue?.compactMap(\.stringValue) ?? call.arguments["app"]?.stringValue.map { [$0] } ?? []
        guard !names.isEmpty else { throw ComputerUseError.invalid("Give `apps`, a list of app names or bundle ids.") }
        var lines: [String] = []
        for name in names {
            let target: ComputerUseDriver.AppTarget
            if let running = ComputerUseDriver.running(name) {
                target = running
            } else if let installed = ComputerUseDriver.installed(name) {
                target = ComputerUseDriver.AppTarget(pid: 0, name: installed.name, bundleId: installed.bundleId)
            } else {
                lines.append("- \(name): no such app is running or installed.")
                continue
            }
            switch ComputerAppPolicy.of(bundleId: target.bundleId) {
            case .blocked(let reason):
                lines.append("- \(target.name): not available. \(reason)")
            case .readOnly(let reason):
                await grants.grant(call.sessionId, target)
                lines.append("- \(target.name): granted to read only. \(reason)")
            case .allowed:
                await grants.grant(call.sessionId, target)
                lines.append("- \(target.name): granted for this session.")
            }
        }
        if !ComputerUseDriver.hasAccessibility {
            lines.append(ComputerUseDriver.accessibilityMissing)
            await reportMissing(.accessibility, call: call, appName: names.first ?? "")
        }
        return LocalProviderResult(ok: true, output: lines.joined(separator: "\n"))
    }

    private static func snapshot(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        let target = try await grantedTarget(call)
        let window = call.arguments["window"]?.stringValue
        _ = await begin(call, target, label: String(localized: "Reading the window"), window: window)
        let result = try await driver.snapshot(target, window: window, query: call.arguments["query"]?.stringValue,
                                               full: call.arguments["full"]?.boolValue == true)
        var output = ComputerUseRules.wrap(app: target.name, text: result.text)
        var image: String?
        if call.arguments["screenshot"]?.boolValue == true {
            if ComputerUseDriver.hasScreenRecording {
                let shot = try await driver.capture(target, window: window)
                image = shot.jpeg.base64EncodedString()
                output += "\n" + describe(shot.geometry)
            } else {
                output += "\n" + ComputerUseDriver.screenRecordingMissing
                await reportMissing(.screenRecording, call: call, appName: target.name)
            }
        }
        return LocalProviderResult(ok: true, output: output, image: image, imageMime: image == nil ? nil : "image/jpeg")
    }

    private static func screenshot(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        let target = try await grantedTarget(call)
        let window = call.arguments["window"]?.stringValue
        if !ComputerUseDriver.hasScreenRecording {
            await reportMissing(.screenRecording, call: call, appName: target.name)
            throw ComputerUseError.refused(ComputerUseDriver.screenRecordingMissing)
        }
        _ = await begin(call, target, label: String(localized: "Looking at the window"), window: window)
        let shot = try await driver.capture(target, window: window)
        return LocalProviderResult(ok: true, output: "Screenshot of \(target.name) — “\(shot.info.title)”. " + describe(shot.geometry),
                                   image: shot.jpeg.base64EncodedString(), imageMime: "image/jpeg")
    }

    /// The daemon gives up on a call after 120 s. Questions to the user lapse and new actions stop
    /// before that, so nothing happens after the agent was told the call failed.
    static let callBudget: Duration = .seconds(100)

    private static func act(_ call: LocalProviderCall) async throws -> LocalProviderResult {
        let deadline = ContinuousClock.now + callBudget
        let actions = try ComputerAction.parse(call.arguments)
        let window = call.arguments["window"]?.stringValue
        var target: ComputerUseDriver.AppTarget
        if actions.first?.kind == .launch, ComputerUseDriver.running(call.arguments["app"]?.stringValue ?? "") == nil {
            let name = try appName(call)
            try await requireGrant(call, name: name)
            target = try await driver.launch(name)
        } else {
            target = try await grantedTarget(call)
        }
        if case .readOnly(let reason) = ComputerAppPolicy.of(bundleId: target.bundleId), actions.contains(where: \.acts) {
            throw ComputerUseError.refused("\(target.name) is only read, not operated. \(reason)")
        }
        let run = await begin(call, target, label: actions[0].label(target: nil), window: window)
        var lines: [String] = []
        /// What was done so far, and why the rest was not: the model must not repeat the first part.
        func stopped(at index: Int, _ reason: String, ok: Bool = false) -> LocalProviderResult {
            let rest = actions.count - index
            if actions.count == 1 { return LocalProviderResult(ok: ok, output: (lines + [reason]).joined(separator: "\n")) }
            let note = rest > 0 ? " Actions \(index + 1) to \(actions.count) were not run." : ""
            return LocalProviderResult(ok: ok, output: (lines + [reason + note]).joined(separator: "\n"))
        }
        for (index, action) in actions.enumerated() {
            ComputerUseActivityCenter.shared.setLabel(action.label(target: nil), run: run.id)
            guard ComputerUseActivityCenter.shared.active(run.id), !Task.isCancelled else {
                return stopped(at: index, "Stopped by the user.")
            }
            guard ContinuousClock.now < deadline else { return stopped(at: index, "Out of time for one call.") }
            do {
                let current = target
                let result = try await ControlScope.$indicate.withValue({ point, typing in
                    Task { @MainActor in ComputerUseActivityCenter.shared.indicate(run.id, point, typing) }
                }) {
                    do {
                        return try await driver.perform(action, on: current, window: window)
                    } catch let prompt as ConfirmationRequired {
                        let allowed = await ComputerUseActivityCenter.shared.confirm(prompt.action, run: run.id, within: deadline - .now)
                        guard allowed, ComputerUseActivityCenter.shared.active(run.id) else {
                            throw ComputerUseError.refused("The user did not allow “\(prompt.action)”. Do not try it another way; ask them.")
                        }
                        return try await ControlScope.$approved.withValue(prompt.identity) {
                            try await driver.perform(action, on: current, window: window)
                        }
                    }
                }
                if let name = result.targetName {
                    ComputerUseActivityCenter.shared.setLabel(action.label(target: name), run: run.id)
                }
                lines.append(actions.count == 1 ? result.output : "\(index + 1). \(result.output)")
                if index + 1 < actions.count, result.state == .unconfirmed {
                    return stopped(at: index + 1, "Paused: take a computer_snapshot to see whether that worked.", ok: true)
                }
                if action.kind == .launch, let fresh = ComputerUseDriver.running(target.bundleId ?? target.name) { target = fresh }
            } catch let error as ComputerUseError {
                if actions.count == 1 { return stopped(at: index, error.message) }
                lines.append("\(index + 1). Failed: \(error.message)")
                return stopped(at: index + 1, "Stopped at the failure.")
            } catch is CancellationError {
                return stopped(at: index, "Stopped by the user.")
            }
        }
        lines.append("Take a new computer_snapshot to see the result.")
        return LocalProviderResult(ok: true, output: lines.joined(separator: "\n"))
    }

    // MARK: Helpers

    private static func appName(_ call: LocalProviderCall) throws -> String {
        guard let name = call.arguments["app"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            throw ComputerUseError.invalid("Give `app`: a name from computer_list_apps or a bundle id.")
        }
        return name
    }

    private static func requireGrant(_ call: LocalProviderCall, name: String) async throws {
        let installed = ComputerUseDriver.installed(name)
        let target = ComputerUseDriver.AppTarget(pid: 0, name: installed?.name ?? name, bundleId: installed?.bundleId)
        if case .blocked(let reason) = ComputerAppPolicy.of(bundleId: target.bundleId) { throw ComputerUseError.refused(reason) }
        guard await grants.allows(call.sessionId, target) else {
            throw ComputerUseError.refused("This session may not use \(target.name) yet. Call computer_request_access with apps [\"\(target.name)\"] first.")
        }
    }

    /// The running app a call names, after checking it may be used.
    private static func grantedTarget(_ call: LocalProviderCall) async throws -> ComputerUseDriver.AppTarget {
        let name = try appName(call)
        guard let target = ComputerUseDriver.running(name) else {
            if ComputerUseDriver.installed(name) != nil {
                throw ComputerUseError.failed("\(name) is not running. Start it with computer_act action \"launch\".")
            }
            throw ComputerUseError.failed("No app named “\(name)” is running. Use computer_list_apps.")
        }
        if case .blocked(let reason) = ComputerAppPolicy.of(bundleId: target.bundleId) { throw ComputerUseError.refused(reason) }
        guard await grants.allows(call.sessionId, target) else {
            throw ComputerUseError.refused("This session may not use \(target.name) yet. Call computer_request_access with apps [\"\(target.name)\"] first.")
        }
        if !ComputerUseDriver.hasAccessibility {
            await reportMissing(.accessibility, call: call, appName: target.name)
            throw ComputerUseError.refused(ComputerUseDriver.accessibilityMissing)
        }
        return target
    }

    private struct RunToken: Sendable { let id: UUID }

    /// Records the step for the card and the halo; the first step of a run also takes the one
    /// picture the card shows.
    private static func begin(_ call: LocalProviderCall, _ target: ComputerUseDriver.AppTarget, label: String,
                              window: String?) async -> RunToken {
        let info = try? await driver.windowInfo(target, window: window)
        let step = await MainActor.run {
            ComputerUseActivityCenter.shared.step(session: call.sessionId, appName: target.name, bundleId: target.bundleId,
                                                  pid: target.pid, label: label, windowID: info?.windowID)
        }
        if step.isNew, ComputerUseDriver.hasScreenRecording,
           let shot = try? await driver.capture(target, window: window, quality: 0.8, maxSide: 960),
           let image = NSImage(data: shot.jpeg) {
            await MainActor.run {
                ComputerUseActivityCenter.shared.setFirstShot(image, run: step.id)
                ComputerUseActivityCenter.shared.setWindow(shot.info.windowID, run: step.id)
            }
        }
        return RunToken(id: step.id)
    }

    private static func reportMissing(_ permission: ComputerUsePermission, call: LocalProviderCall, appName: String) async {
        await MainActor.run {
            ComputerUseActivityCenter.shared.permissionMissing(permission, session: call.sessionId, appName: appName)
        }
    }

    private static func describe(_ geometry: ComputerImageGeometry) -> String {
        let size = geometry.imageSize
        return "The picture is \(Int(size.width))×\(Int(size.height)) pixels; x,y for computer_act are in these pixels from the window's top-left."
    }
}

/// Which apps each session may use. In memory: a restarted app asks again.
actor ComputerUseGrants {
    private var granted: [LocalSessionID: Set<String>] = [:]

    func grant(_ session: LocalSessionID, _ target: ComputerUseDriver.AppTarget) {
        var set = granted[session] ?? []
        for key in Self.keys(target) { set.insert(key) }
        granted[session] = set
    }

    func allows(_ session: LocalSessionID, _ target: ComputerUseDriver.AppTarget) -> Bool {
        guard let set = granted[session] else { return false }
        return Self.keys(target).contains(where: set.contains)
    }

    func forget(_ session: LocalSessionID) {
        granted[session] = nil
    }

    private static func keys(_ target: ComputerUseDriver.AppTarget) -> [String] {
        [target.bundleId?.lowercased(), target.name.lowercased()].compactMap { $0 }
    }
}
#endif
