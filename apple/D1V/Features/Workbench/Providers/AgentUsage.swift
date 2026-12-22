#if os(macOS)
import SwiftUI

/// How much of its plan a local agent has used, as the daemon's `usage.list` reports it.
struct AgentUsage: Decodable, Identifiable, Sendable {
    struct Window: Decodable, Sendable {
        let label: String
        let used: Double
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
            default: Text(verbatim: label)
            }
        }

        var percent: String { AgentUsage.percent(fraction) }

        var creditsLeft: Text? {
            guard let left, let total else { return nil }
            let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
            return Text("\(left.formatted(number.rounded(rule: .down))) of \(total.formatted(number)) credits left")
        }
    }

    let id, name, status, account: String
    let accounts: [String]
    let windows: [Window]

    /// The sign-in to offer: only where there is no usage and signing in could change that.
    var login: ProviderLogin? {
        guard windows.isEmpty, status != "not_installed" else { return nil }
        guard id == "codebuddy" || ["denied", "no_credentials", "no_plan"].contains(status) else { return nil }
        return ProviderLogin(rawValue: id)
    }

    var reason: LocalizedStringKey {
        switch status {
        case "denied": "Access denied. Check your login."
        case "not_installed": "CLI not found"
        case "no_credentials": "No readable login"
        case "no_plan": "This account has no OpenCode Go plan"
        default: "Usage unavailable"
        }
    }

    /// The rings, outside in: the longer limit around the shorter one, as in the sidebar.
    var rings: [Double?] { windows.prefix(2).reversed().map(\.fraction) }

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

    /// Whether usage showing up means the sign-in worked: not when it was there before.
    private var endsWithUsage = false

    private struct Snapshot: Decodable, Sendable { let providers: [AgentUsage] }

    /// Reads usage again, after switching an agent's account when one is given. Keeps the last
    /// numbers when it fails.
    func refresh(_ store: LocalAgentStore, switching id: String? = nil, to account: String? = nil) async {
        guard !loading, store.connection.isConnected else { return }
        loading = true
        defer { loading = false }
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
        if let login, endsWithUsage, providers.contains(where: { $0.id == login.rawValue && !$0.windows.isEmpty }) { endSignIn() }
    }

    /// Starts a sign-in, or returns to the one already running for that agent.
    func signIn(_ login: ProviderLogin, command: String? = nil) {
        if self.login == login, terminal?.hasExited == false { return }
        terminal?.close()
        self.login = login
        endsWithUsage = !providers.contains { $0.id == login.rawValue && !$0.windows.isEmpty }
        terminal = LocalTerminal(cwd: NSHomeDirectory(), command: command ?? login.command)
    }

    func endSignIn() {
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
                    Text(agent.reason).font(.caption).foregroundStyle(.secondary)
                } else if agent.accounts.count > 1 {
                    Menu {
                        ForEach(agent.accounts, id: \.self) { account in
                            Button(account) { Task { await center.refresh(store, switching: agent.id, to: account) } }
                        }
                    } label: { Text(verbatim: agent.account) }
                        .fixedSize()
                } else {
                    (agent.windows.first?.creditsLeft ?? Text("System default")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let login = agent.login {
                Button { center.signIn(login) } label: { Label("Sign In", systemImage: "terminal") }
                    .fixedSize()
                    .disabled(center.login == login && center.terminal?.hasExited == false)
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
    /// The agents most people have, with two limits each: they get a tile with large rings.
    private static let featured = ["claude", "codex"]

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
            card(average).frame(width: 340).padding(16)
        }
        .task(id: store.connection.isConnected) { await center.refresh(store) }
    }

    private func card(_ average: (short: Double?, week: Double?)) -> some View {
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
                if center.loading { ProgressView().controlSize(.small) }
                Button { open() } label: { Label("See all", systemImage: "arrow.up.right") }
                    .buttonStyle(.bordered)
            }
            if center.providers.isEmpty {
                if !center.loading { Text("Usage unavailable").font(.caption).foregroundStyle(.secondary) }
            } else {
                let tiles = Self.featured.compactMap { id in center.providers.first { $0.id == id } }
                HStack(alignment: .top, spacing: 10) {
                    ForEach(tiles) { tile($0) }
                }
                .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 10) {
                    ForEach(center.providers.filter { !Self.featured.contains($0.id) }) { row($0) }
                }
            }
        }
    }

    private func tile(_ agent: AgentUsage) -> some View {
        VStack(spacing: 8) {
            AgentGauge(agent: agent, size: 76)
            Text(verbatim: agent.name).font(.callout.weight(.semibold)).lineLimit(1)
            if agent.windows.isEmpty {
                Text(agent.reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                signInButton(agent)
            } else {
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
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ agent: AgentUsage) -> some View {
        HStack(spacing: 10) {
            AgentGauge(agent: agent, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: agent.name).font(.callout.weight(.medium))
                Group {
                    if let window = agent.windows.first {
                        window.creditsLeft ?? window.title
                    } else {
                        Text(agent.reason)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if agent.windows.isEmpty {
                signInButton(agent)
            } else {
                Text(verbatim: agent.windows.map(\.percent).joined(separator: " · "))
                    .font(.callout.weight(.medium)).monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func signInButton(_ agent: AgentUsage) -> some View {
        if let login = agent.login {
            Button("Sign In") {
                center.signIn(login)
                open()
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func open() {
        showUsage = false
        openSettings()
    }
}
#endif
