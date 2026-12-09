import Charts
import SwiftUI

/// Wallet credit that was added to the account, newest first.
struct CreditHistoryView: View {
    let state: LoadingState<[CreditIssuance]>

    var body: some View {
        List {
            switch state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .failed(let error):
                ErrorStateView(error: error).listRowBackground(Color.clear)
            case .loaded(let items):
                if items.isEmpty {
                    ContentUnavailableView {
                        Label("No Credit Yet", systemImage: "creditcard")
                    } description: {
                        Text("Credit included with a plan or added to your wallet appears here.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(items) { item in
                        row(item)
                    }
                }
            }
        }
        .platformGroupedListStyle()
        .navigationTitle("Credit History")
        .inlineNavigationTitle()
    }

    private func row(_ item: CreditIssuance) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title(item))
                HStack(spacing: 6) {
                    if let date = item.issuedDate {
                        Text(verbatim: PlanFormat.day(date))
                    }
                    if let expires = item.expirationDate {
                        if expires < Date() {
                            Text("Expired \(PlanFormat.day(expires))")
                        } else {
                            Text("Expires \(PlanFormat.day(expires))")
                        }
                    } else if !item.isExpiring {
                        Text("Never expires")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: DS.Spacing.m)
            Text(verbatim: (item.amountUSD >= 0 ? "+" : "−") + PlanFormat.usd(abs(item.amountUSD)))
                .monospacedDigit()
                .foregroundStyle(item.amountUSD >= 0 ? Color.green : Color.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func title(_ item: CreditIssuance) -> LocalizedStringKey {
        switch item.kind {
        case .subscription: return "Plan credit"
        case .topUp: return "Wallet top-up"
        case .gift: return "Credit from D1V"
        case .refund: return "Refund"
        case .other: return "Credit"
        }
    }
}

/// Subscription payments and top-ups, newest first.
struct OrderHistoryView: View {
    let state: LoadingState<[OrderItem]>

    var body: some View {
        List {
            switch state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .failed(let error):
                ErrorStateView(error: error).listRowBackground(Color.clear)
            case .loaded(let items):
                if items.isEmpty {
                    ContentUnavailableView {
                        Label("No Orders Yet", systemImage: "doc.text")
                    } description: {
                        Text("Your plan purchases appear here.")
                    }
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(items) { item in
                        row(item)
                    }
                }
            }
        }
        .platformGroupedListStyle()
        .navigationTitle("Order History")
        .inlineNavigationTitle()
    }

    private func row(_ item: OrderItem) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                title(item)
                if let date = item.createdDate {
                    Text(verbatim: PlanFormat.day(date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: DS.Spacing.m)
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: item.amount.formatted(.currency(code: item.currency)))
                    .monospacedDigit()
                status(item)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func title(_ item: OrderItem) -> Text {
        if item.isTopUp { return Text("Wallet top-up") }
        guard let plan = item.plan else { return Text(verbatim: item.packageName) }
        switch item.period {
        case .yearly: return Text("\(plan.displayName) · Yearly")
        case .monthly: return Text("\(plan.displayName) · Monthly")
        case nil: return Text(verbatim: plan.displayName)
        }
    }

    @ViewBuilder
    private func status(_ item: OrderItem) -> some View {
        switch item.status {
        case "paid": StatusPill("Paid", tone: .success)
        case "cancelled", "canceled": StatusPill("Cancelled", tone: .neutral)
        case "past_due": StatusPill("Payment failed", tone: .danger)
        default: StatusPill(verbatim: item.status.capitalized, tone: .neutral)
        }
    }
}

/// AI usage by month and by project, drawn with Swift Charts.
struct UsageHistoryView: View {
    @Environment(AppEnvironment.self) private var environment

    @State private var months = 6
    @State private var state: LoadingState<LLMUsage> = .idle

    var body: some View {
        Form {
            Section {
                Picker("Period", selection: $months) {
                    Text("3 months").tag(3)
                    Text("6 months").tag(6)
                    Text("12 months").tag(12)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            switch state {
            case .idle, .loading:
                Section {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 180)
                }
            case .failed(let error):
                Section {
                    ErrorStateView(error: error) { Task { await load() } }
                }
            case .loaded(let usage):
                content(usage)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("AI Usage")
        .inlineNavigationTitle()
        .task(id: months) { await load() }
        .refreshableOnCommand { await load() }
    }

    @ViewBuilder
    private func content(_ usage: LLMUsage) -> some View {
        let totals = usage.monthlyTotals(months: months)
        let ranked = usage.rankedProjects
        if ranked.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("No AI Usage Yet", systemImage: "chart.bar.xaxis")
                } description: {
                    Text("Usage appears here once you start building with AI.")
                }
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: DS.Spacing.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: PlanFormat.usd(usage.totalCostUSD))
                            .font(.title.weight(.bold))
                            .monospacedDigit()
                        Text("\(PlanFormat.tokens(usage.totalInputTokens)) tokens in · \(PlanFormat.tokens(usage.totalOutputTokens)) tokens out")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)

                    Chart(totals) { month in
                        BarMark(
                            x: .value("Month", month.date, unit: .month),
                            y: .value("Cost", month.costUSD)
                        )
                        .foregroundStyle(Color.accentColor.gradient)
                        .cornerRadius(4)
                        .accessibilityLabel(Text(month.date, format: .dateTime.month(.wide).year()))
                        .accessibilityValue(Text(verbatim: PlanFormat.usd(month.costUSD)))
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .month, count: months > 6 ? 2 : 1)) { _ in
                            AxisValueLabel(format: .dateTime.month(.abbreviated), centered: true)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let cost = value.as(Double.self) {
                                    Text(verbatim: PlanFormat.usd(cost, fraction: 0...0))
                                }
                            }
                        }
                    }
                    .frame(height: 200)
                }
                .padding(.vertical, DS.Spacing.xs)
            } header: {
                Text("Cost by month")
            }

            Section {
                ForEach(ranked) { project in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: project.projectName.isEmpty ? project.projectId : project.projectName)
                                if project.archived {
                                    StatusPill("Archived", tone: .neutral)
                                }
                            }
                            Text("\(PlanFormat.tokens(project.totalInputTokens)) tokens in · \(PlanFormat.tokens(project.totalOutputTokens)) tokens out")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: DS.Spacing.m)
                        Text(verbatim: PlanFormat.usd(project.totalCostUSD)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("By project")
            } footer: {
                Text("AI usage is paid from your wallet credit.")
            }
        }
    }

    private func load() async {
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await environment.commerce.llmUsage(months: months))
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { state = .failed(apiError) }
        }
    }
}

/// Direct (Developer ID) Mac build only: adds wallet credit through web checkout.
struct TopUpSheet: View {
    @Environment(PurchaseStore.self) private var purchases
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var amount = 25.0
    @State private var isWorking = false
    @State private var errorMessage: String?

    private static let presets: [Double] = [25, 50, 100, 200]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Amount", selection: $amount) {
                        ForEach(TopUpSheet.presets, id: \.self) { value in
                            Text(verbatim: PlanFormat.usd(value, fraction: 0...0)).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: {
                    Text("Amount")
                } footer: {
                    Text("Checkout opens in your browser. Credit you add never expires.")
                }
                if let errorMessage {
                    Section { InlineBanner(verbatim: errorMessage) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Credit")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { start() }
                        .disabled(isWorking)
                }
            }
        }
        #if os(macOS)
        .frame(width: 420, height: 240)
        #endif
    }

    private func start() {
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                openURL(try await purchases.topUpCheckoutURL(amountUSD: amount))
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}
