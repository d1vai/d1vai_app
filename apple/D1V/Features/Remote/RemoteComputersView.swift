#if os(iOS)
import SwiftUI

/// The account's computers with Cloud Computer on.
struct RemoteComputersView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppRouter.self) private var router

    @State private var openedId: String?
    @State private var pairing: RemoteComputer?
    @State private var offline: RemoteComputer?
    @State private var paused: RemoteComputer?
    @State private var switchError: String?

    private var computers: RemoteComputers { environment.remoteComputers }

    var body: some View {
        content
            .navigationTitle("Computers")
            .navigationDestination(item: $openedId) { id in
                if let computer = computers.computer(id) {
                    RemoteSessionsView(session: computers.session(for: computer), platform: computer.platform)
                }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    await computers.refresh()
                    #if DEBUG
                    openDemoScreen()
                    #endif
                    try? await Task.sleep(for: .seconds(20))
                }
            }
            .refreshableOnCommand { await computers.refresh() }
            .sheet(item: $pairing) { computer in
                RemotePairingView(computers: computers, computer: computer) {
                    pairing = nil
                    openedId = computer.id
                }
            }
            .alert(offline.map { String(localized: "\($0.name) is offline") } ?? "", isPresented: Binding(
                get: { offline != nil }, set: { if !$0 { offline = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The Mac must be awake and online, with Cloud Computer on.")
            }
            .alert(paused.map { String(localized: "\($0.name) is paused by your plan") } ?? "", isPresented: Binding(
                get: { paused != nil }, set: { if !$0 { paused = nil } }), presenting: paused) { computer in
                Button("Use This Computer Instead") { use(computer) }
                    .keyboardShortcut(.defaultAction)
                Button("Upgrade Plan") { router.open(.plan) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(verbatim: RemoteComputerText.pausedMessage(computers.limit))
            }
            .errorAlert("Something Went Wrong", message: $switchError)
    }

    @ViewBuilder
    private var content: some View {
        if !computers.computers.isEmpty {
            List {
                Section {
                    ForEach(computers.computers) { computer in
                        Button { tap(computer) } label: { RemoteComputerRow(computer: computer) }
                            .tint(.primary)
                    }
                } footer: {
                    if let error = computers.error {
                        Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle") }
                    } else {
                        VStack(alignment: .leading, spacing: DS.Spacing.s) {
                            if let coverage = RemoteComputerText.coverage(computers.limit) {
                                Text(verbatim: coverage)
                            }
                            Text("Connections are end-to-end encrypted. Sessions stay on your computer.")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        } else if computers.hasLoaded {
            ScrollView {
                RemoteComputersEmptyView(account: auth.user?.email ?? auth.user?.profileName ?? "")
                    .padding(DS.Spacing.xl)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
            }
            .background(Color.groupedBackground)
        } else if let error = computers.error {
            ContentUnavailableView {
                Label("Couldn't Load", systemImage: "wifi.exclamationmark")
            } description: {
                Text(verbatim: error)
            } actions: {
                Button("Try Again") { Task { await computers.refresh() } }
                    .buttonStyle(.bordered)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func use(_ computer: RemoteComputer) {
        Task {
            do {
                guard try await computers.use(computer.id), let now = computers.computer(computer.id), now.isOnline else { return }
                tap(now)
            } catch {
                switchError = RemoteComputers.message(error)
            }
        }
    }

    private func tap(_ computer: RemoteComputer) {
        if computer.isPaused {
            paused = computer
        } else if !computer.isOnline {
            offline = computer
        } else if computer.isAllowed {
            openedId = computer.id
        } else {
            pairing = computer
        }
    }

    #if DEBUG
    private func openDemoScreen() {
        guard let screen = RemoteDemoScreen.take(.computers) else { return }
        switch screen {
        case "pair": pairing = computers.computers.first { !$0.isAllowed }
        case "offline-alert": offline = computers.computers.first { !$0.isOnline }
        case "offline": openedId = computers.computers.first { !$0.isOnline }?.id
        case "list", "empty", "paused-list": break
        case "paused": paused = computers.computers.first { $0.isPaused }
        case "paused-sessions": openedId = computers.computers.first { $0.isPaused }?.id
        default: openedId = computers.computers.first { $0.isOnline && $0.isAllowed }?.id
        }
    }
    #endif
}

private struct RemoteComputerRow: View {
    let computer: RemoteComputer
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 40

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: RemoteComputerText.symbol(name: computer.name, platform: computer.platform))
                    .font(.title2)
                    .foregroundStyle(computer.isOnline ? Color.accentColor : Color.secondary)
                    .frame(width: iconWidth)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: computer.name).font(.body.weight(.medium))
                HStack(spacing: 6) {
                    Circle()
                        .fill(computer.isOnline ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(verbatim: RemoteComputerText.presence(computer))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                Text(verbatim: RemoteComputerText.detail(computer))
                    .font(.subheadline)
                    .foregroundStyle(computer.isOnline && !computer.isAllowed && !computer.isPaused ? Color.accentColor : Color.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if computer.isOnline, !computer.isPaused {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, DS.Spacing.xs)
        .opacity(computer.isOnline ? 1 : 0.55)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// How to turn Cloud Computer on.
private struct RemoteComputersEmptyView: View {
    let account: String

    var body: some View {
        VStack(spacing: DS.Spacing.xl) {
            VStack(spacing: DS.Spacing.m) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Use your Mac from here")
                    .font(.title2.weight(.semibold))
                Text("Start, follow and approve its coding sessions from this device. The work keeps running on the Mac.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                step(1, Text("Open D1V for Mac and sign in as \(account)."))
                step(2, Text("Click your avatar at the bottom of the sidebar and turn on Cloud Computer."))
                step(3, Text("Your Mac appears here. Choose it and allow this device on the Mac."))
            }
            .padding(DS.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
    }

    private func step(_ number: Int, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.m) {
            Image(systemName: "\(number).circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .accessibilityLabel(Text(verbatim: "\(number)"))
            text.font(.body).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
