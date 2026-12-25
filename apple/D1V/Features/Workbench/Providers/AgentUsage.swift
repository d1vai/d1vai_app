#if os(macOS)
import SwiftUI

/// How much of its plan a local agent has used, as the daemon's `usage.list` reports it.
struct AgentUsage: Decodable, Identifiable, Sendable {
    struct Window: Decodable, Sendable {
        let label: String
        let used: Double
        /// The models the limit is for, where an agent has separate limits for groups of models.
        var group: String?
        /// Credits, where the provider counts them.
        var left: Double?
        var total: Double?

        /// The share used, 0 to 1; nil when the provider sent something that is not a percentage.
        var fraction: Double? { used.isFinite && (0...100).contains(used) ? used / 100 : nil }

        var isShort: Bool { ["5h", "5-hour", "five_hour"].contains(label.lowercased()) }
        var isWeek: Bool { ["7d", "168h", "weekly", "week"].contains(label.lowercased()) }
        var isLongerThanWeek: Bool {
            let label = label.lowercased()
            guard let suffix = label.last, suffix == "d" || suffix == "h", let count = Double(label.dropLast()) else { return false }
            return suffix == "d" ? count > 7 : count > 168
        }

        var title: Text {
            switch label {
            case "AI": Text("Premium requests")
            case "credits": Text("Credits")
            default: Text(verbatim: group.map { "\($0) · \(label)" } ?? label)
            }
        }

        var percent: String { AgentUsage.percent(fraction) }

        var creditsLeft: Text? {
            guard let left, let total else { return nil }
            let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
            return Text("\(left.formatted(number.rounded(rule: .down))) of \(total.formatted(number)) credits left")
        }
    }

    /// What the agent recorded on this Mac in the last 7 days, where its provider sets no limits.
    struct Week: Decodable, Sendable {
        let tokens, cost: Double

        var text: Text {
            let count = tokens.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
            guard cost >= 0.01 else { return Text("\(count) tokens in 7 days") }
            return Text("\(count) tokens, \(cost.formatted(.currency(code: "USD"))) in 7 days")
        }
    }

    let id, name, status, account: String
    let accounts: [String]
    let windows: [Window]
    /// The services it is signed in to, by its own ids (OpenCode works with any of them).
    var connected: [String]?
    var week: Week?
    /// Where the daemon found its command. A terminal's PATH may not have it: the ChatGPT app,
    /// for one, brings Codex along inside itself.
    var commandDir: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, status, account, accounts, windows, connected, week
        case commandDir = "command_dir"
    }

    var isInstalled: Bool { status != "not_installed" }
    /// It works, but there is no limit to show.
    var isSignedIn: Bool { status == "signed_in" }

    /// The sign-in to offer wherever there is no usage to show. An agent that is not installed
    /// is installed first.
    var login: ProviderLogin? {
        guard windows.isEmpty, !isSignedIn else { return nil }
        return ProviderLogin(rawValue: id)
    }

    /// It cannot answer until the user signs in. Usage that could not be read says nothing about
    /// that, so `unavailable` does not count; nor does `denied`, since the agents renew their own
    /// logins. CodeBuddy does not.
    var requiresSignIn: Bool {
        ["not_installed", "no_credentials"].contains(status) || (id == "codebuddy" && status == "denied")
    }
    /// The agent behind `provider` when its models cannot be used until the user signs in: it says
    /// so, or its login was refused and all it lists is a default. So too when Codex listed no
    /// models of the account, whatever its usage says: an old login can still read the limits.
    static func signedOut(_ provider: LocalModelProvider, in agents: [AgentUsage]) -> AgentUsage? {
        guard provider.kind == .agent, let agent = agents.first(where: { "agent:\($0.id)" == provider.id }) else { return nil }
        if isUnlisted(provider) { return agent }
        guard agent.windows.isEmpty else { return nil }
        return agent.requiresSignIn || (agent.status == "denied" && onlyDefault(provider)) ? agent : nil
    }

    /// Codex always lists its account's models when its login works, so a default alone means
    /// they could not be read.
    static func isUnlisted(_ provider: LocalModelProvider) -> Bool {
        provider.id == "agent:codex" && onlyDefault(provider)
    }

    private static func onlyDefault(_ provider: LocalModelProvider) -> Bool {
        provider.models.allSatisfy { $0.id == "default" }
    }

    /// There is a login, but it did not get the usage.
    var needsNewLogin: Bool { ["denied", "unavailable", "rate_limited"].contains(status) }
    /// The numbers are from before: the provider did not answer this time.
    var isStale: Bool { !windows.isEmpty && status != "ok" }

    var signInTitle: LocalizedStringKey { needsNewLogin ? "Sign In Again" : "Sign In" }

    /// Under the agent's name when it has no limits to show.
    var detail: Text {
        guard isSignedIn else { return Text(reason) }
        let names = (connected ?? []).map { $0 == "opencode" ? "OpenCode" : $0 == "opencode-go" ? "OpenCode Go" : $0 }
        return names.isEmpty ? Text("Signed in") : Text("Signed in: \(names.formatted(.list(type: .and, width: .narrow)))")
    }

    var reason: LocalizedStringKey {
        switch status {
        case "denied": "Access denied. Check your login."
        case "not_installed": "CLI not found"
        case "no_credentials": "No readable login"
        case "no_plan": "This account has no OpenCode Go plan"
        case "rate_limited": "Checked too often. Try again in a few minutes."
        default: "Usage unavailable"
        }
    }

    /// The rings, outside in: the longer limit around the shorter one, as in the sidebar. With
    /// several groups of models, those of the first one, which is the provider's own.
    var rings: [Double?] { windows.filter { $0.group == windows.first?.group }.prefix(2).reversed().map(\.fraction) }

    /// One line per group of models, when there is more than one: "Gemini: 5h 10%, 7d 40%".
    var groupLines: [String] {
        var groups: [String] = []
        for group in windows.compactMap(\.group) where !groups.contains(group) { groups.append(group) }
        guard groups.count > 1 else { return [] }
        return groups.map { group in
            let limits = windows.filter { $0.group == group }.map { "\($0.label) \($0.percent)" }
            return "\(group): \(limits.joined(separator: ", "))"
        }
    }

    /// A little use does not read as none.
    static func percent(_ fraction: Double?) -> String {
        guard let fraction else { return "—" }
        if fraction > 0, fraction < 0.005 { return "<1%" }
        return fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    /// Each provider counts at most once per limit. A percentage is used as reported, since
    /// providers do not expose comparable quota sizes.
    static func averages(_ providers: [AgentUsage]) -> (short: Double?, week: Double?) {
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        let windows = providers.map { $0.windows.filter { $0.fraction != nil } }
        return (mean(windows.compactMap { $0.first(where: \.isShort)?.fraction }),
                // Prefer a weekly limit; a longer one stands in for it.
                mean(windows.compactMap { ($0.first(where: \.isWeek) ?? $0.first(where: \.isLongerThanWeek))?.fraction }))
    }
}

/// The agents' usage and the sign-in in progress, shared by the sidebar and the settings page.
/// The sign-in lives here, not in a view, so leaving the page or the app does not end it.
@MainActor
@Observable
final class AgentUsageCenter {
    static let shared = AgentUsageCenter()

    private(set) var providers: [AgentUsage] = []
    private(set) var loading = false
    private(set) var failed = false
    private(set) var login: ProviderLogin?
    private(set) var terminal: LocalTerminal?
    /// The sign-in could not start its command, so it runs again with a new installation. Once:
    /// if that fails too, the user decides.
    private(set) var repairing = false
    /// Something changed while a refresh was running, so its answer may already be old.
    private var refreshAgain = false

    /// Whether usage showing up means the sign-in worked: not when it was there before.
    private var endsWithUsage = false

    private struct Snapshot: Decodable, Sendable { let providers: [AgentUsage] }

    /// Reads usage again, after switching an agent's account when one is given. Keeps the last
    /// numbers when it fails.
    func refresh(_ store: LocalAgentStore, switching id: String? = nil, to account: String? = nil) async {
        guard store.connection.isConnected else { return }
        guard !loading else {
            if id == nil { refreshAgain = true }
            return
        }
        loading = true
        defer {
            loading = false
            if refreshAgain {
                refreshAgain = false
                Task { await refresh(store) }
            }
        }
        do {
            if let id, let account {
                _ = try await store.client.call("account.switch", ["id": id, "account": account], as: LocalEmpty.self)
            }
            providers = try await store.client.call("usage.list", LocalEmpty(), as: Snapshot.self, timeout: .seconds(15)).providers
            failed = false
        } catch {
            failed = true
        }
        // Signed in: the usage takes the place of the sign-in.
        guard let login, let agent = providers.first(where: { $0.id == login.rawValue }) else { return }
        let finished = terminal?.exitCode == .some(.some(0)) && (agent.isSignedIn || !agent.windows.isEmpty)
        if finished || (endsWithUsage && !agent.windows.isEmpty) { endSignIn() }
    }

    /// Starts a sign-in, or returns to the one already running for that agent. With `installing`,
    /// the agent's own installer runs first when its command is missing.
    func signIn(_ login: ProviderLogin, installing: Bool = false) {
        if self.login == login, terminal?.hasExited == false { return }
        self.login = login
        repairing = false
        endsWithUsage = !providers.contains { $0.id == login.rawValue && !$0.windows.isEmpty }
        run(login.command(installing: installing, foundIn: providers.first { $0.id == login.rawValue }?.commandDir), for: login)
    }

    private func run(_ command: String, for login: ProviderLogin) {
        terminal?.onExit = nil
        terminal?.close()
        let terminal = LocalTerminal(cwd: NSHomeDirectory(), command: command)
        self.terminal = terminal
        terminal.onExit = { [weak self, weak terminal] succeeded in
            guard let self, !succeeded, !repairing, login.repairs else { return }
            Task {
                // The end can be reported before the last lines are drawn.
                try? await Task.sleep(for: .milliseconds(300))
                guard let terminal, self.terminal === terminal, terminal.hasExited,
                      ProviderLogin.couldNotStart(terminal.text) else { return }
                self.repairing = true
                self.run(login.command(reinstalling: true), for: login)
            }
        }
    }

    func endSignIn() {
        terminal?.onExit = nil
        repairing = false
        terminal?.close()
        terminal = nil
        login = nil
        NewSessionCenter.shared.invalidateCatalogs()
    }
}

/// The mark of a local agent.
struct AgentIcon: View {
    let id: String
    var fallback = "terminal"

    var body: some View {
        switch id {
        case "codex": Image("Provider-openai").resizable().scaledToFit()
        case "claude": Image("Provider-claude").resizable().scaledToFit().foregroundStyle(Self.tint(id))
        case "copilot": Image("Provider-githubcopilot").resizable().scaledToFit()
        case "opencode": Image("Provider-opencode").resizable().scaledToFit()
        case "codebuddy": Image("Provider-codebuddy").resizable().scaledToFit().foregroundStyle(.blue)
        case "antigravity": Image("Provider-antigravity").resizable().scaledToFit().foregroundStyle(Self.tint(id))
        case "dsh": Image("Provider-dsh").resizable().scaledToFit().foregroundStyle(Self.tint(id))
        case "mcode": Image("Provider-mcode").resizable().scaledToFit().foregroundStyle(Self.tint(id))
        case "zcode": Image("Provider-zcode").resizable().scaledToFit().foregroundStyle(Self.tint(id))
        default: Image(systemName: fallback)
        }
    }

    /// The color of the agent's rings and bars.
    static func tint(_ id: String) -> Color {
        switch id {
        case "claude": Color(red: 0.85, green: 0.45, blue: 0.30)
        case "codex": Color(red: 0.10, green: 0.66, blue: 0.53)
        case "copilot": Color(red: 0.56, green: 0.42, blue: 0.94)
        case "opencode": Color(red: 0.55, green: 0.57, blue: 0.62)
        case "antigravity": Color(red: 0.26, green: 0.52, blue: 0.96)
        case "dsh": Color(red: 0.30, green: 0.42, blue: 1.00)
        case "mcode": Color(red: 0.91, green: 0.27, blue: 0.38)
        case "zcode": .primary
        default: Color(red: 0.12, green: 0.59, blue: 0.94)
        }
    }
}

/// Concentric usage rings, outermost first: an outer one is lighter than the one inside it.
struct UsageRings<Center: View>: View {
    let values: [Double?]
    let tint: Color
    let lineWidth: CGFloat
    @ViewBuilder let center: Center

    var body: some View {
        ZStack {
            ForEach(values.indices, id: \.self) { index in
                let isInner = index == values.count - 1
                ring(values[index], tint: tint.opacity(isInner ? 1 : 0.55))
                    .padding(CGFloat(index) * (lineWidth * 1.5 + 1))
            }
            center
        }
        .accessibilityHidden(true)
    }

    private func ring(_ value: Double?, tint: Color) -> some View {
        ZStack {
            Circle().strokeBorder(.quaternary, lineWidth: lineWidth)
            if let value, value > 0 {
                Circle().trim(from: 0, to: value)
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(lineWidth / 2)
            }
        }
    }
}

extension UsageRings where Center == EmptyView {
    init(values: [Double?], tint: Color, lineWidth: CGFloat) {
        self.init(values: values, tint: tint, lineWidth: lineWidth) { EmptyView() }
    }
}

/// An agent's mark inside its usage rings; an empty ring when it reports nothing.
private struct AgentGauge: View {
    let agent: AgentUsage
    let size: CGFloat

    var body: some View {
        UsageRings(values: agent.rings.isEmpty ? [nil] : agent.rings, tint: AgentIcon.tint(agent.id), lineWidth: size > 50 ? 5 : 3) {
            AgentIcon(id: agent.id).frame(width: size * 0.34, height: size * 0.34)
        }
        .frame(width: size, height: size)
    }
}

/// Settings > Model Providers: the usage of each agent, with its account or a way to sign in.
struct AgentUsageSection: View {
    let store: LocalAgentStore
    private let center = AgentUsageCenter.shared

    var body: some View {
        Section {
            if center.failed || (center.providers.isEmpty && !center.loading) {
                Text("Usage unavailable").foregroundStyle(.secondary)
            }
            ForEach(center.providers) { row($0) }
        } header: {
            HStack {
                Text("Local agent usage")
                Spacer()
                if center.loading { ProgressView().controlSize(.small) }
                Button("Refresh usage") { Task { await center.refresh(store) } }
                    .disabled(center.loading || !store.connection.isConnected)
            }
        } footer: {
            Text("Local agents receive the conversation history. Usage comes from the provider.")
        }
        .task(id: store.connection.isConnected) { await center.refresh(store) }
    }

    private func row(_ agent: AgentUsage) -> some View {
        HStack(spacing: 12) {
            AgentGauge(agent: agent, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: agent.name)
                if agent.windows.isEmpty {
                    agent.detail.font(.caption).foregroundStyle(.secondary)
                } else if agent.accounts.count > 1 {
                    Menu {
                        ForEach(agent.accounts, id: \.self) { account in
                            Button(account) { Task { await center.refresh(store, switching: agent.id, to: account) } }
                        }
                    } label: { Text(verbatim: agent.account) }
                        .fixedSize()
                } else {
                    (agent.isStale ? Text("Could not update. These are the last numbers.")
                        : agent.windows.first?.creditsLeft ?? Text("System default")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let login = agent.login {
                Button { center.signIn(login, installing: !agent.isInstalled) } label: {
                    if agent.isInstalled { Label(agent.signInTitle, systemImage: "terminal") }
                    else { Label("Install and Sign In", systemImage: "arrow.down.circle") }
                }
                .fixedSize()
                .disabled(center.login == login && center.terminal?.hasExited == false)
                .help(agent.isInstalled ? Text(agent.signInTitle) : Text("Runs the official installer: \(login.installer)"))
            } else if agent.isSignedIn {
                agent.week?.text.foregroundStyle(.secondary).monospacedDigit()
                if let login = ProviderLogin(rawValue: agent.id) {
                    Button { center.signIn(login) } label: { Label("Add Sign-In", systemImage: "plus") }
                        .labelStyle(.iconOnly)
                        .help(Text("Add Sign-In"))
                        .disabled(center.login == login && center.terminal?.hasExited == false)
                }
            } else {
                Grid(horizontalSpacing: 8, verticalSpacing: 4) {
                    ForEach(agent.windows.indices, id: \.self) { index in
                        let window = agent.windows[index]
                        GridRow {
                            window.title.font(.caption).foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
                            UsageMeter(value: window.fraction, tint: AgentIcon.tint(agent.id)).frame(width: 90)
                            Text(verbatim: window.percent).monospacedDigit().fixedSize().gridColumnAlignment(.trailing)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct UsageMeter: View {
    let value: Double?
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    if let value, value > 0 {
                        Capsule().fill(tint).frame(width: max(4, geometry.size.width * value))
                    }
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// The sidebar's usage button: the average of the agents' limits as rings, each agent in a popover.
struct LocalUsageRings: View {
    let store: LocalAgentStore
    let openSettings: () -> Void

    @State private var showUsage = false
    private let center = AgentUsageCenter.shared

    // Resolve a concrete color before handing it to any AppKit-backed progress control.
    private static let usageBlue = Color(red: 0.12, green: 0.59, blue: 0.94)

    var body: some View {
        let average = AgentUsage.averages(center.providers)
        Button {
            showUsage.toggle()
            if showUsage { Task { await center.refresh(store) } }
        } label: {
            UsageRings(values: [average.week, average.short], tint: Self.usageBlue, lineWidth: 2)
                .frame(width: 20, height: 20)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text("Model usage"))
        .accessibilityLabel(Text("Model usage"))
        .popover(isPresented: $showUsage, arrowEdge: .bottom) {
            LocalUsageCard(providers: center.providers, loading: center.loading) { login in
                center.signIn(login)
                open()
            } openSettings: { open() }
        }
        .task(id: store.connection.isConnected) { await center.refresh(store) }
    }

    private func open() {
        showUsage = false
        openSettings()
    }
}

/// The popover of the sidebar's rings: the agents on this Mac and their limits. Agents that are not
/// installed are left to Settings, which "See all" opens; the card is as tall as what it lists.
struct LocalUsageCard: View {
    let providers: [AgentUsage]
    let loading: Bool
    let signIn: (ProviderLogin) -> Void
    let openSettings: () -> Void

    /// The agents most people have, with two limits each: they get a tile with large rings.
    private static let featured = ["claude", "codex"]

    static func tiles(_ providers: [AgentUsage]) -> [AgentUsage] {
        featured.compactMap { id in providers.first { $0.id == id && $0.isInstalled } }
    }

    static func rows(_ providers: [AgentUsage]) -> [AgentUsage] {
        providers.filter { $0.isInstalled && !featured.contains($0.id) }
    }

    var body: some View {
        let average = AgentUsage.averages(providers)
        let tiles = Self.tiles(providers), rows = Self.rows(providers)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Model usage").font(.headline)
                    if average.short != nil || average.week != nil {
                        Text("Average: 5h \(AgentUsage.percent(average.short)), 7d \(AgentUsage.percent(average.week))")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(action: openSettings) { Label("See all", systemImage: "arrow.up.right") }
                    .buttonStyle(.bordered)
            }
            if providers.isEmpty {
                if !loading { Text("Usage unavailable").font(.caption).foregroundStyle(.secondary) }
            } else if tiles.isEmpty, rows.isEmpty {
                Text("No local agents are installed yet. Choose See all to install one.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if tiles.count == 1 {
                    wideTile(tiles[0])
                } else if !tiles.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(tiles) { tile($0) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if !rows.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(rows) { row($0) }
                    }
                }
            }
        }
        .frame(width: 340)
        .padding(16)
    }

    /// The only tile: across the card, instead of half of it beside a gap.
    private func wideTile(_ agent: AgentUsage) -> some View {
        HStack(spacing: 14) {
            AgentGauge(agent: agent, size: 64)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: agent.name).font(.callout.weight(.semibold)).lineLimit(1)
                if agent.windows.isEmpty {
                    agent.detail.font(.caption).foregroundStyle(.secondary)
                } else {
                    limits(agent)
                }
            }
            Spacer(minLength: 0)
            if agent.windows.isEmpty { signInButton(agent) }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private func tile(_ agent: AgentUsage) -> some View {
        VStack(spacing: 8) {
            AgentGauge(agent: agent, size: 76)
            Text(verbatim: agent.name).font(.callout.weight(.semibold)).lineLimit(1)
            if agent.windows.isEmpty {
                agent.detail.font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                signInButton(agent)
            } else {
                limits(agent)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private func limits(_ agent: AgentUsage) -> some View {
        HStack(spacing: 12) {
            ForEach(agent.windows.indices, id: \.self) { index in
                let window = agent.windows[index]
                HStack(spacing: 4) {
                    // The outer ring is the lighter one.
                    Circle().fill(AgentIcon.tint(agent.id).opacity(index == 0 ? 1 : 0.55)).frame(width: 6, height: 6)
                    window.title.foregroundStyle(.secondary)
                    Text(verbatim: window.percent).monospacedDigit().fontWeight(.medium)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
        .font(.caption)
    }

    private func row(_ agent: AgentUsage) -> some View {
        HStack(spacing: 10) {
            AgentGauge(agent: agent, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: agent.name).font(.callout.weight(.medium))
                Group {
                    if !agent.groupLines.isEmpty {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(agent.groupLines, id: \.self) { Text(verbatim: $0) }
                        }
                        .monospacedDigit()
                    } else if let window = agent.windows.first {
                        window.creditsLeft ?? window.title
                    } else if agent.isSignedIn, let week = agent.week {
                        week.text
                    } else {
                        agent.detail
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if agent.isSignedIn {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).help(agent.detail)
            } else if agent.windows.isEmpty {
                signInButton(agent)
            } else if agent.groupLines.isEmpty {
                Text(verbatim: agent.windows.map(\.percent).joined(separator: " · "))
                    .font(.callout.weight(.medium)).monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func signInButton(_ agent: AgentUsage) -> some View {
        if let login = agent.login {
            Button(agent.signInTitle) { signIn(login) }
            .controlSize(.small)
            .fixedSize()
        }
    }
}
#endif
