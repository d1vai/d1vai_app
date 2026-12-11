import Observation
import SwiftUI
#if !DIRECT_DISTRIBUTION
import StoreKit
#endif

/// Wallet balances, credit history and orders behind the Plan & Usage screen.
@MainActor
@Observable
final class PlanStore {
    private(set) var balances: LoadingState<WalletBalances> = .idle
    private(set) var issuances: LoadingState<[CreditIssuance]> = .idle
    private(set) var orders: LoadingState<[OrderItem]> = .idle

    @ObservationIgnored private let service: CommerceService

    init(service: CommerceService) {
        self.service = service
    }

    func load(force: Bool = false) async {
        async let a: Void = loadBalances(force: force)
        async let b: Void = loadIssuances(force: force)
        async let c: Void = loadOrders(force: force)
        _ = await (a, b, c)
    }

    private func loadBalances(force: Bool) async {
        await fetch(\.balances, force: force) { try await self.service.walletBalances() }
    }

    private func loadIssuances(force: Bool) async {
        await fetch(\.issuances, force: force) { try await self.service.creditIssuances() }
    }

    private func loadOrders(force: Bool) async {
        await fetch(\.orders, force: force) { try await self.service.orders() }
    }

    private func fetch<T>(_ keyPath: ReferenceWritableKeyPath<PlanStore, LoadingState<T>>, force: Bool,
                          _ work: @escaping () async throws -> T) async {
        if !force, self[keyPath: keyPath].value != nil { return }
        if self[keyPath: keyPath].value == nil { self[keyPath: keyPath] = .loading }
        do {
            self[keyPath: keyPath] = .loaded(try await work())
        } catch {
            let apiError = error.asAPIError
            if apiError.isCancelled {
                if self[keyPath: keyPath].value == nil { self[keyPath: keyPath] = .idle }
            } else if self[keyPath: keyPath].value == nil {
                self[keyPath: keyPath] = .failed(apiError)
            }
        }
    }

    /// The newest subscription order, used by the direct build to offer cancel or resume.
    var latestSubscriptionOrder: OrderItem? {
        orders.value?.first { !$0.isTopUp }
    }
}

/// Plan & Usage screen: current plan, limits, usage and the entry point to upgrading.
/// Shown from the sidebar on iPad / Mac and as a sheet on iPhone; hosted in a navigation stack.
struct PlanUsageView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(MembershipStore.self) private var membership
    @Environment(PurchaseStore.self) private var purchases
    @Environment(\.openURL) private var openURL

    @State private var store: PlanStore?
    @State private var showPaywall = false
    @State private var showManageSubscriptions = false
    @State private var showTopUp = false
    @State private var showUsage = false
    @State private var showCredits = false
    @State private var showOrders = false
    @State private var confirmCancel = false
    @State private var isWorking = false
    @State private var notice: String?
    @State private var errorMessage: String?

    init() {}

    var body: some View {
        Form {
            planSection
            usageSection
            includedSection
            walletSection
            historySection
            manageSection
        }
        .formStyle(.grouped)
        .navigationTitle("Plan & Usage")
        .refreshableOnCommand { await reload(force: true) }
        .toolbar {
            #if os(macOS)
            ToolbarItem {
                Button {
                    Task { await reload(force: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            #endif
        }
        .task {
            if store == nil { store = PlanStore(service: environment.commerce) }
            await reload(force: false)
            #if DEBUG
            if DemoRoute.consume("paywall") { showPaywall = true }
            if DemoRoute.consume("usage") { showUsage = true }
            if DemoRoute.consume("credits") { showCredits = true }
            if DemoRoute.consume("orders") { showOrders = true }
            #endif
        }
        .sheet(isPresented: $showPaywall) { PaywallView() }
        .sheet(isPresented: $showTopUp) { TopUpSheet() }
        .navigationDestination(isPresented: $showUsage) { UsageHistoryView() }
        .navigationDestination(isPresented: $showCredits) { CreditHistoryView(state: store?.issuances ?? .idle) }
        .navigationDestination(isPresented: $showOrders) { OrderHistoryView(state: store?.orders ?? .idle) }
        #if os(iOS) && !DIRECT_DISTRIBUTION
        .manageSubscriptionsSheet(isPresented: $showManageSubscriptions)
        #endif
        .confirmationDialog("Stop Renewing Your Plan?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Stop Renewing", role: .destructive) { cancelWebPlan() }
            Button("Keep Plan", role: .cancel) {}
        } message: {
            Text("Your plan stays active until the end of the period you've paid for, then your account moves to Free.")
        }
        .onChange(of: purchases.checkoutReturn) { _, result in
            guard let result else { return }
            purchases.checkoutReturn = nil
            if result == .success {
                notice = String(localized: "Thanks! Your payment is being confirmed. It can take a moment to show up here.")
                Task { await reload(force: true) }
            }
        }
        .alert("Plan & Usage", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: notice ?? "")
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    // MARK: - Sections

    private var current: Membership? { membership.membership }

    private var changePlanTitle: LocalizedStringKey {
        current?.plan == .free ? "Upgrade" : "Change Plan"
    }

    private var planSection: some View {
        Section {
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
                    Text(verbatim: (current?.plan ?? .free).displayName)
                        .font(.title2.weight(.bold))
                    if current?.source == "grant" {
                        StatusPill("Gift", systemImage: "gift.fill", tone: .info)
                    }
                    Spacer(minLength: 0)
                }
                if let current {
                    PlanFormat.sourceLine(for: current)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, DS.Spacing.xs)
            .redacted(reason: current == nil ? .placeholder : [])
            .accessibilityElement(children: .combine)

            Button {
                showPaywall = true
            } label: {
                Label(changePlanTitle, systemImage: "sparkles")
            }
            .disabled(current == nil)
        } header: {
            Text("Current plan")
        }
    }

    private var usageSection: some View {
        let display = current ?? PlanUsageView.placeholder
        return Section {
            UsageBar(
                "Projects",
                systemImage: "square.stack.3d.up",
                value: Text("\(display.usage.projects) of \(display.limits.maxProjects)"),
                fraction: display.projectsFraction
            )
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                UsageBar(
                    "Cloud workspace hours",
                    systemImage: "clock",
                    value: hoursText(display),
                    fraction: display.workspaceFraction
                )
                if display.plan.features.hoursAreLimitedTime {
                    HStack(spacing: 6) {
                        LimitedTimeTag()
                        Text("This allowance may change.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Usage this period")
        } footer: {
            if let reset = display.periodEndDate {
                Text("Cloud workspace hours cover cloud workspaces and cloud agents. Usage resets on \(PlanFormat.day(reset)).")
            }
        }
        .redacted(reason: current == nil ? .placeholder : [])
    }

    private var includedSection: some View {
        let display = current ?? PlanUsageView.placeholder
        return Section {
            LabeledContent {
                Text(PlanFormat.profileName(display.limits.workspaceProfile))
            } label: {
                Label("Container performance", systemImage: "cpu")
            }
            LabeledContent {
                Text("\(display.limits.workspaceStorageGib) GB")
            } label: {
                Label("Workspace storage", systemImage: "internaldrive")
            }
        } header: {
            Text("Included in your plan")
        }
        .redacted(reason: current == nil ? .placeholder : [])
    }

    @ViewBuilder
    private var walletSection: some View {
        Section {
            switch store?.balances ?? .idle {
            case .idle, .loading:
                LabeledContent("Total balance") { Text(verbatim: "$00.00") }
                    .redacted(reason: .placeholder)
            case .failed(let error):
                InlineBanner(verbatim: error.userMessage)
            case .loaded(let balances):
                LabeledContent {
                    Text(verbatim: PlanFormat.usd(balances.totalUSD))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                } label: {
                    Label("Total balance", systemImage: "creditcard")
                }
                LabeledContent {
                    Text(verbatim: PlanFormat.usd(balances.expiringUSD)).monospacedDigit()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Plan credit")
                        if balances.expiringUSD > 0, let date = DateParsing.parse(balances.expiringExpiresAt) {
                            Text("Expires \(PlanFormat.day(date))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                LabeledContent {
                    Text(verbatim: PlanFormat.usd(balances.nonExpiringUSD)).monospacedDigit()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Permanent credit")
                        Text("Never expires")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if AppDistribution.isDirect {
                Button {
                    showTopUp = true
                } label: {
                    Label("Add Credit", systemImage: "plus.circle")
                }
            }
        } header: {
            Text("Wallet")
        } footer: {
            Text("Wallet credit pays for AI usage. Plan credit is used first and expires at the end of each period.")
        }
    }

    private var historySection: some View {
        Section {
            Button { showUsage = true } label: { historyRow("AI Usage", systemImage: "chart.bar.xaxis") }
            Button { showCredits = true } label: { historyRow("Credit History", systemImage: "list.bullet.rectangle") }
            Button { showOrders = true } label: { historyRow("Order History", systemImage: "doc.text") }
        }
        .buttonStyle(.plain)
    }

    private func historyRow(_ title: LocalizedStringKey, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var manageSection: some View {
        Section {
            switch purchases.mode {
            case .storeKit, .demo:
                if current?.source == "subscription" || purchases.activeProductID != nil {
                    Button {
                        manageSubscription()
                    } label: {
                        Label("Manage Subscription", systemImage: "gearshape")
                    }
                }
                Button {
                    restore()
                } label: {
                    HStack {
                        Label("Restore Purchases", systemImage: "arrow.clockwise")
                        if purchases.isRestoring {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(purchases.isRestoring)
            case .web:
                if let order = store?.latestSubscriptionOrder, current?.plan != .free, current?.source == "subscription" {
                    if order.status == "cancelled" {
                        Button {
                            resumeWebPlan()
                        } label: {
                            Label("Resume Renewal", systemImage: "arrow.clockwise")
                        }
                        .disabled(isWorking)
                    } else {
                        Button(role: .destructive) {
                            confirmCancel = true
                        } label: {
                            Label("Stop Renewing", systemImage: "xmark.circle")
                        }
                        .disabled(isWorking)
                    }
                }
            }
        } footer: {
            if purchases.planIsManagedElsewhere {
                Text("Your current plan wasn't purchased with this Apple Account, so it can't be changed here.")
            } else if purchases.mode != .web {
                Text("Subscriptions are billed to your Apple Account and renew automatically until cancelled.")
            }
        }
    }

    // MARK: - Actions

    private func reload(force: Bool) async {
        async let data: Void? = store?.load(force: force)
        // This page shows the plan, so read it fresh whenever the page opens: a plan granted
        // or changed elsewhere (admin console, website) shows up without a manual refresh.
        async let plan: Void = membership.refresh()
        if force {
            await purchases.syncEntitlements()
        }
        _ = await (data, plan)
    }

    private func hoursText(_ membership: Membership) -> Text {
        guard let limit = membership.workspaceHoursLimit else { return Text("Unlimited") }
        let used = min(membership.workspaceHoursUsed, limit)
        return Text("\(PlanUsageCard.hours(used)) of \(PlanUsageCard.hours(limit)) h")
    }

    private func manageSubscription() {
        #if os(iOS)
        showManageSubscriptions = true
        #else
        openURL(AppLinks.manageAppStoreSubscriptions)
        #endif
    }

    private func restore() {
        Task {
            switch await purchases.restore() {
            case .restored(let plan):
                Haptics.success()
                notice = String(localized: "Your \(plan.displayName) plan has been restored.")
                await store?.load(force: true)
            case .nothingToRestore:
                notice = String(localized: "No active subscription was found for this Apple Account.")
            case .failed(let message):
                errorMessage = message
            }
        }
    }

    private func cancelWebPlan() {
        runWebAction { try await purchases.cancelWebPlan() }
    }

    private func resumeWebPlan() {
        runWebAction { try await purchases.resumeWebPlan() }
    }

    private func runWebAction(_ action: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await action()
                await store?.load(force: true)
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }

    private static let placeholder = Membership(
        isMember: false, plan: .free, source: "free",
        limits: .init(maxProjects: 10, workspaceSecondsPerMonth: 3 * 3600, workspaceProfile: "basic", workspaceStorageGib: 5),
        usage: .init(projects: 3, workspaceSeconds: 3600, periodEnd: "2027-01-01T00:00:00Z")
    )
}

#if DEBUG
#Preview {
    NavigationStack { PlanUsageView() }
        .appEnvironment(.demo())
}
#endif
