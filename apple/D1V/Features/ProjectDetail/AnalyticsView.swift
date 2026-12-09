import Charts
import SwiftUI

extension AnalyticsRange {
    var title: LocalizedStringKey {
        switch self {
        case .day: return "24 Hours"
        case .week: return "7 Days"
        case .month: return "30 Days"
        case .quarter: return "90 Days"
        }
    }
}

/// Visitor analytics: key figures, a page-view trend and the top pages, referrers and countries.
struct AnalyticsView: View {
    let store: ProjectDetailStore

    @State private var range: AnalyticsRange = .week
    @State private var snapshot = Loader<AnalyticsSnapshot>()
    @State private var online: Int?
    @State private var isActivating = false

    private var isEnabled: Bool { !(store.project.analyticsId ?? "").isEmpty }

    var body: some View {
        if isEnabled {
            content
        } else {
            ActivationView(
                title: "Analytics Is Off",
                systemImage: "chart.xyaxis.line",
                message: "See how many people visit, which pages they read and where they come from. No cookies, no personal data.",
                actionTitle: "Turn On Analytics",
                isWorking: isActivating,
                action: activate
            )
        }
    }

    private var content: some View {
        LoadStateView(state: snapshot.state, retry: { Task { await load(force: true) } }) { data in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.l) {
                    Picker("Time Range", selection: $range) {
                        ForEach(AnalyticsRange.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 420)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: DS.Spacing.m)], spacing: DS.Spacing.m) {
                        MetricTile(title: "Online Now", value: online.map(Format.count) ?? "–", systemImage: "circle.fill", tone: .success)
                        MetricTile(title: "Page Views", value: Format.count(data.series.totalPageviews), systemImage: "doc.text")
                        MetricTile(title: "Visits", value: Format.count(data.series.totalSessions), systemImage: "person.2")
                        MetricTile(
                            title: "Views per Visit",
                            value: data.series.viewsPerVisit.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "–",
                            systemImage: "square.stack"
                        )
                    }

                    card("Page Views") { trend(data.series) }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: DS.Spacing.l, alignment: .top)], spacing: DS.Spacing.l) {
                        card("Top Pages") { breakdown(data.pages) { $0.isEmpty ? "/" : $0 } }
                        card("Top Referrers") {
                            breakdown(data.referrers) { $0.isEmpty ? String(localized: "Direct / None") : $0 }
                        }
                        card("Top Countries") { breakdown(data.countries, label: AnalyticsView.countryName) }
                    }
                }
                .padding(DS.Spacing.l)
                .frame(maxWidth: 1080, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color.groupedBackground)
            .refreshableOnCommand { await load(force: true) }
            .opacity(snapshot.isRefreshing ? 0.6 : 1)
            .animation(.default, value: snapshot.isRefreshing)
        }
        .task(id: range) {
            await load(force: false)
        }
        .task {
            // Live visitor count, refreshed while the screen is visible.
            while !Task.isCancelled {
                if let count = try? await store.service.activeVisitors(projectId: store.project.id) { online = count }
                try? await Task.sleep(for: .seconds(15))
            }
        }
        #if os(macOS)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await load(force: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        #endif
    }

    private func card<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            Text(title).font(.headline)
            content()
        }
        .padding(DS.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous).strokeBorder(.quaternary)
        }
    }

    // MARK: - Trend

    private struct TrendPoint: Identifiable {
        let id: String
        let date: Date
        let value: Double
        let series: String
    }

    @ViewBuilder
    private func trend(_ series: AnalyticsSeries) -> some View {
        let views = String(localized: "Page views")
        let visits = String(localized: "Visits")
        let unit: Calendar.Component = range == .day ? .hour : .day
        let viewPoints = series.pageviews.compactMap { point in
            point.date().map { TrendPoint(id: "v\(point.x)", date: $0, value: point.y, series: views) }
        }
        let visitPoints = series.sessions.compactMap { point in
            point.date().map { TrendPoint(id: "s\(point.x)", date: $0, value: point.y, series: visits) }
        }
        if viewPoints.isEmpty {
            ContentUnavailableView("No Visits in This Period", systemImage: "chart.bar.xaxis")
                .frame(height: 200)
        } else {
            Chart {
                ForEach(viewPoints) { point in
                    BarMark(
                        x: .value("Time", point.date, unit: unit),
                        y: .value("Count", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .cornerRadius(2)
                }
                ForEach(visitPoints) { point in
                    LineMark(
                        x: .value("Time", point.date, unit: unit),
                        y: .value("Count", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
            }
            .chartForegroundStyleScale([views: Color.accentColor.opacity(0.55), visits: Color.orange])
            .chartLegend(position: .top, alignment: .leading)
            .frame(height: 220)
            .accessibilityLabel(Text("Page views and visits over time"))
        }
    }

    // MARK: - Breakdown

    @ViewBuilder
    private func breakdown(_ points: [AnalyticsPoint], label: @escaping (String) -> String) -> some View {
        if points.isEmpty {
            Text("No data yet")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
        } else {
            let top = points.map(\.y).max() ?? 1
            VStack(spacing: 6) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    HStack {
                        Text(verbatim: label(point.x))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: DS.Spacing.s)
                        Text(verbatim: Format.count(Int(point.y)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, DS.Spacing.s)
                    .padding(.vertical, 5)
                    .background(alignment: .leading) {
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .frame(width: max(4, proxy.size.width * (top > 0 ? point.y / top : 0)))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    /// "🇩🇪 Germany" for `DE`; the raw value when it is not a region code.
    static func countryName(_ code: String) -> String {
        let upper = code.uppercased()
        guard upper.count == 2, upper.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return code.isEmpty ? String(localized: "Unknown") : code
        }
        let flag = String(String.UnicodeScalarView(upper.unicodeScalars.compactMap { UnicodeScalar(127_397 + $0.value) }))
        let name = Locale.current.localizedString(forRegionCode: upper) ?? upper
        return "\(flag) \(name)"
    }

    // MARK: - Loading

    private func load(force: Bool) async {
        let range = range
        await snapshot.load(key: range, force: force) { [service = store.service, id = store.project.id] in
            try await service.analyticsSnapshot(projectId: id, range: range)
        }
    }

    private func activate() {
        isActivating = true
        Task {
            defer { isActivating = false }
            do {
                let analyticsId = try await store.service.enableAnalytics(projectId: store.project.id)
                await store.refreshProject(force: true)
                if !isEnabled, let analyticsId, !analyticsId.isEmpty {
                    var project = store.project
                    project.analyticsId = analyticsId
                    store.adopt(project)
                }
            } catch {
                store.report(error)
            }
        }
    }
}
