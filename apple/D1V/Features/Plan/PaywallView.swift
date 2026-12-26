import SwiftUI
#if !DIRECT_DISTRIBUTION
import StoreKit
#endif

/// Upgrade screen listing the paid plans. Present it as a sheet; it provides its own navigation stack.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(MembershipStore.self) private var membership
    @Environment(PurchaseStore.self) private var purchases
    #if !DIRECT_DISTRIBUTION
    @Environment(\.purchase) private var purchaseAction
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var period: BillingPeriod = .monthly
    @State private var alert: PaywallAlert?
    @State private var didPickInitialPeriod = false

    init() {}

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DS.Spacing.xl) {
                    header
                    switch purchases.offers {
                    case .idle, .loading:
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, minHeight: 240)
                    case .failed(let error):
                        unavailable(error)
                    case .loaded(let offers):
                        periodPicker(offers)
                        if let note = managedNote {
                            InlineBanner(note, systemImage: "info.circle.fill", tone: .info)
                                .frame(maxWidth: 560)
                        }
                        plans(offers)
                    }
                    footer
                }
                .padding(DS.Spacing.l)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .background(Color.groupedBackground)
            .navigationTitle("Plans")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(purchases.isPurchasing)
                }
            }
            .interactiveDismissDisabled(purchases.isPurchasing)
            .task {
                await purchases.loadOffers()
                if !didPickInitialPeriod {
                    didPickInitialPeriod = true
                    if let active = purchases.activeSubscription { period = active.period }
                }
            }
            .alert(item: $alert) { alert in
                Alert(title: Text(alert.title), message: Text(verbatim: alert.message), dismissButton: .default(Text("OK")))
            }
        }
        #if os(macOS)
        // The minimum still fits three plan cards side by side, and stays inside the main window
        // at its smallest size (820 × 540) instead of hanging over its edges.
        .frame(minWidth: 780, idealWidth: 920, minHeight: 520, idealHeight: 720)
        #else
        .modifier(PageSizedSheet())
        #endif
    }

    // MARK: - Pieces

    private var currentPlan: Plan { membership.plan }

    private var header: some View {
        VStack(spacing: DS.Spacing.s) {
            Text("Build more with D1V")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Every paid plan includes wallet credit for AI usage each month, more projects and more cloud workspace time.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
        }
        .padding(.top, DS.Spacing.s)
    }

    private func periodPicker(_ offers: [PlanOffer]) -> some View {
        VStack(spacing: 6) {
            Picker("Billing period", selection: $period) {
                Text("Monthly").tag(BillingPeriod.monthly)
                Text("Yearly").tag(BillingPeriod.yearly)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 320)
            .disabled(purchases.isPurchasing)

            if let percent = offers.bestYearlySavingsPercent {
                Text("Save up to \(percent)% with yearly billing")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.green)
            }
        }
    }

    private func plans(_ offers: [PlanOffer]) -> some View {
        let stacked = VStack(spacing: DS.Spacing.l) {
            ForEach([Plan.launch, .build, .free], id: \.self) { plan in
                card(plan, offers: offers).frame(maxWidth: 480)
            }
        }
        // Three 230-point columns break plan names and prices mid-word at accessibility text
        // sizes, so those sizes always get the stacked layout.
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: DS.Spacing.l) {
                        ForEach([Plan.free, .build, .launch], id: \.self) { plan in
                            card(plan, offers: offers).frame(minWidth: 220, idealWidth: 236, maxWidth: 320)
                        }
                    }
                    stacked
                }
            }
        }
    }

    private func card(_ plan: Plan, offers: [PlanOffer]) -> some View {
        let offer = offers.offer(plan, period)
        let active = purchases.activeSubscription
        let change: PlanChange? = offer.map {
            PlanChange.evaluate(target: $0.plan, targetPeriod: $0.period, current: currentPlan,
                                currentPeriod: active?.plan == currentPlan ? active?.period : nil)
        }
        return PlanCard(
            plan: plan,
            offer: offer,
            change: change,
            isCurrentPlan: plan == currentPlan,
            isPopular: plan == .launch,
            savingsPercent: period == .yearly ? offers.yearlySavingsPercent(for: plan) : nil,
            isPurchasing: offer.map { purchases.purchasingProductID == $0.productID } ?? false,
            isDisabled: purchases.isPurchasing || changesAreBlocked,
            buy: { if let offer { buy(offer) } }
        )
    }

    /// A plan bought elsewhere (or, on the web build, any active subscription) can't be swapped here.
    private var changesAreBlocked: Bool {
        if purchases.planIsManagedElsewhere { return true }
        return purchases.mode == .web && currentPlan != .free && membership.membership?.source == "subscription"
    }

    private var managedNote: LocalizedStringKey? {
        guard changesAreBlocked else { return nil }
        if purchases.mode == .web {
            return "To switch plans, stop renewing your current plan in Plan & Usage, then pick a new plan when it ends."
        }
        return "Your current plan wasn't purchased with this Apple Account, so it can't be changed here."
    }

    private func unavailable(_ error: APIError) -> some View {
        ContentUnavailableView {
            Label("Plans Unavailable", systemImage: "bag.badge.questionmark")
        } description: {
            Text(verbatim: error.userMessage)
        } actions: {
            Button("Try Again") {
                Task { await purchases.loadOffers(force: true) }
            }
            .buttonStyle(.bordered)
        }
        .frame(minHeight: 260)
    }

    private var footer: some View {
        VStack(spacing: DS.Spacing.m) {
            Group {
                if purchases.mode == .web {
                    Text("Checkout opens in your browser. Plans renew automatically at the price shown until you stop renewing in Plan & Usage.")
                } else {
                    Text("Plans renew automatically at the price shown for each period until cancelled. Payment is charged to your Apple Account. Cancel at least 24 hours before the period ends in your App Store account settings. Upgrades take effect immediately; other changes take effect at the next renewal.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 560)

            if purchases.mode != .web {
                Button {
                    restore()
                } label: {
                    if purchases.isRestoring {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Restore Purchases")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(purchases.isRestoring || purchases.isPurchasing)
            }

            HStack(spacing: DS.Spacing.l) {
                Link("Terms of Use", destination: AppLinks.termsOfUse)
                Text(verbatim: "·").foregroundStyle(.tertiary).accessibilityHidden(true)
                Link("Privacy Policy", destination: AppLinks.privacyPolicy)
            }
            .font(.footnote)
        }
        .padding(.bottom, DS.Spacing.l)
    }

    // MARK: - Actions

    private func buy(_ offer: PlanOffer) {
        Task {
            #if !DIRECT_DISTRIBUTION
            let action = purchaseAction
            let outcome = await purchases.purchase(offer) { product, options in
                try await action(product, options: options)
            }
            #else
            let outcome = await purchases.purchase(offer)
            #endif
            switch outcome {
            case .purchased:
                Haptics.success()
                dismiss()
            case .cancelled:
                break
            case .pending:
                alert = PaywallAlert(title: "Waiting for Approval",
                                     message: String(localized: "Your purchase needs approval. Your plan will update automatically once it's approved."))
            case .checkout(let url):
                openURL(url)
                dismiss()
            case .failed(let message):
                Haptics.warning()
                alert = PaywallAlert(title: "Purchase Not Completed", message: message)
            }
        }
    }

    private func restore() {
        Task {
            switch await purchases.restore() {
            case .restored:
                Haptics.success()
                dismiss()
            case .nothingToRestore:
                alert = PaywallAlert(title: "Nothing to Restore",
                                     message: String(localized: "No active subscription was found for this Apple Account."))
            case .failed(let message):
                alert = PaywallAlert(title: "Restore Failed", message: message)
            }
        }
    }
}

private struct PaywallAlert: Identifiable {
    let id = UUID()
    let title: LocalizedStringKey
    let message: String
}

/// One plan on the paywall: price, included credit, key benefits and the action button.
private struct PlanCard: View {
    let plan: Plan
    let offer: PlanOffer?
    let change: PlanChange?
    let isCurrentPlan: Bool
    let isPopular: Bool
    let savingsPercent: Int?
    let isPurchasing: Bool
    let isDisabled: Bool
    let buy: () -> Void

    private var features: PlanFeatures { plan.features }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack(spacing: DS.Spacing.s) {
                Text(verbatim: plan.displayName)
                    .font(.title3.weight(.bold))
                if isCurrentPlan {
                    StatusPill("Current", systemImage: "checkmark", tone: .success)
                } else if isPopular {
                    StatusPill("Popular", systemImage: "star.fill", tone: .info)
                }
                Spacer(minLength: 0)
            }

            price

            if let offer, let credit = offer.creditPerMonthUSD {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "creditcard.fill").imageScale(.small)
                    Text("Includes \(PlanFormat.usd(credit)) wallet credit every month")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.s)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            } else if plan == .free {
                Text("Pay only for the AI usage you need.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                benefit(Text("\(features.maxProjects) projects"))
                benefit(Text("\(features.maxCloudComputers) cloud computers"))
                if let hours = features.workspaceHoursPerMonth {
                    benefit(Text("\(hours) cloud workspace hours a month"), limitedTime: features.hoursAreLimitedTime)
                } else {
                    benefit(Text("Unlimited cloud workspace hours"))
                }
                benefit(Text("\(Text(PlanFormat.profileName(features.workspaceProfile))) containers"))
                benefit(Text("\(features.storageGib) GB workspace storage"))
            }

            Spacer(minLength: 0)
            action
        }
        .padding(DS.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(isPopular ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), lineWidth: isPopular ? 2 : 1)
        }
    }

    @ViewBuilder
    private var price: some View {
        if let offer {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: offer.displayPrice)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    if offer.period == .yearly {
                        Text("per year")
                    } else {
                        Text("per month")
                    }
                }
                .foregroundStyle(.primary)
                if offer.period == .yearly {
                    HStack(spacing: 6) {
                        Text("\(offer.pricePerMonth.formatted(offer.priceFormat)) a month, billed yearly")
                        if let savingsPercent {
                            Text("Save \(savingsPercent)%")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.green)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        } else if plan == .free {
            Text("Free")
                .font(.system(.largeTitle, design: .rounded).weight(.bold))
        } else {
            Text("Not available right now")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func benefit(_ text: Text, limitedTime: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
            Image(systemName: "checkmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            if limitedTime {
                // Beside the text when there is room; below it in a narrow card, where the tag
                // would otherwise squeeze the text into three or four short lines.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.s) {
                        text.font(.subheadline).lineLimit(1)
                        LimitedTimeTag()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        text.font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        LimitedTimeTag()
                    }
                }
            } else {
                text
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        if let offer, let change {
            VStack(spacing: 6) {
                Button(action: buy) {
                    ZStack {
                        buttonTitle(offer, change).opacity(isPurchasing ? 0 : 1)
                        if isPurchasing { ProgressView().controlSize(.small) }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(isPopular || change == .upgrade ? Color.accentColor : Color.accentColor.opacity(0.85))
                .disabled(isDisabled || change == .current)

                if let note = effectNote(change) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
        } else if plan == .free, isCurrentPlan {
            Text("Your current plan")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private func buttonTitle(_ offer: PlanOffer, _ change: PlanChange) -> Text {
        switch change {
        case .subscribe: return Text("Get \(plan.displayName)")
        case .upgrade: return Text("Upgrade to \(plan.displayName)")
        case .downgrade: return Text("Switch to \(plan.displayName)")
        case .switchPeriod: return offer.period == .yearly ? Text("Switch to Yearly") : Text("Switch to Monthly")
        case .current: return Text("Current Plan")
        }
    }

    private func effectNote(_ change: PlanChange) -> LocalizedStringKey? {
        switch change {
        case .upgrade: return "Takes effect immediately."
        case .downgrade: return "Takes effect when your current period ends."
        case .switchPeriod: return "Takes effect at your next renewal."
        case .subscribe, .current: return nil
        }
    }
}

#if DEBUG
#Preview {
    PaywallView()
        .appEnvironment(.demo())
}
#endif

#if os(iOS)
/// On iPad the default form sheet is too narrow to compare three plans side by side.
private struct PageSizedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
#endif
