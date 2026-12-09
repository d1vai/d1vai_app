import SwiftUI

/// Custom domains: the built-in address, added domains with their DNS setup, verify and remove.
struct DomainsView: View {
    let store: ProjectDetailStore

    @Environment(\.openURL) private var openURL
    @State private var showAdd = false
    @State private var newDomain = ""
    @State private var isAdding = false
    @State private var verifying: Set<Int> = []
    @State private var expanded: Set<Int> = []
    @State private var pendingDelete: ProjectDomain?

    var body: some View {
        LoadStateView(state: store.domains.state, retry: { Task { await store.loadDomains(force: true) } }) { list in
            List {
                if let platform = list.platformDomain, let url = WebLink.url(platform) {
                    Section {
                        LinkRow(title: "Built-in Address", systemImage: "checkmark.seal", url: url, store: store)
                    } footer: {
                        Text("Always available, even when you add your own domain.")
                    }
                }

                Section {
                    if list.domains.isEmpty {
                        ContentUnavailableView {
                            Label("No Custom Domains", systemImage: "globe")
                        } description: {
                            Text("Use a domain you own, like www.example.com, for your live site.")
                        } actions: {
                            Button("Add Domain") { showAdd = true }
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        ForEach(list.domains) { domain in
                            row(domain)
                        }
                    }
                } header: {
                    if !list.domains.isEmpty { Text("Custom Domains") }
                } footer: {
                    if list.domains.contains(where: { !$0.isVerified }) {
                        Text("Add the DNS records at your domain provider, then verify. Changes can take up to an hour to spread.")
                    }
                }
            }
            .platformGroupedListStyle()
            .refreshableOnCommand { await store.loadDomains(force: true) }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isAdding {
                    ProgressView()
                } else {
                    Button {
                        showAdd = true
                    } label: {
                        Label("Add Domain", systemImage: "plus")
                    }
                }
            }
        }
        .task {
            await store.loadDomains()
            // Show the records of domains that still need them.
            if expanded.isEmpty {
                expanded = Set((store.domains.value?.domains ?? []).filter { !$0.isVerified }.map(\.id))
            }
        }
        .alert("Add Domain", isPresented: $showAdd) {
            TextField("www.example.com", text: $newDomain)
                .autocorrectionDisabled()
                #if os(iOS)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                #endif
            Button("Add", action: add)
            Button("Cancel", role: .cancel) { newDomain = "" }
        } message: {
            Text("Enter a domain you own. You'll get the DNS records to add next.")
        }
        .confirmationDialog(
            Text("Remove “\(pendingDelete?.domain ?? "")”?"),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { domain in
            Button("Remove Domain", role: .destructive) { delete(domain) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Visitors can no longer reach your site at this address.")
        }
    }

    private func row(_ domain: ProjectDomain) -> some View {
        let isExpanded = Binding(
            get: { expanded.contains(domain.id) },
            set: { if $0 { expanded.insert(domain.id) } else { expanded.remove(domain.id) } }
        )
        return DisclosureGroup(isExpanded: isExpanded) {
            if let message = domain.errorMessage, !message.isEmpty, !domain.isVerified {
                Label {
                    Text(verbatim: message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.footnote)
            }
            if domain.verification.isEmpty {
                Text(domain.isVerified ? "DNS is set up correctly." : "No DNS records to show yet. Try verifying in a moment.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(domain.verification, id: \.self) { record in
                    recordRow(record)
                }
            }
            if !domain.isVerified {
                Button {
                    verify(domain)
                } label: {
                    if verifying.contains(domain.id) {
                        HStack(spacing: DS.Spacing.s) {
                            ProgressView().controlSize(.small)
                            Text("Checking DNS…")
                        }
                    } else {
                        Label("Verify", systemImage: "checkmark.shield")
                    }
                }
                .disabled(verifying.contains(domain.id))
            }
        } label: {
            HStack(spacing: DS.Spacing.s) {
                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text(verbatim: domain.domain)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: DS.Spacing.s) {
                        if domain.isVerified {
                            StatusPill("Verified", systemImage: "checkmark.seal", tone: .success)
                        } else {
                            StatusPill("Waiting for DNS", systemImage: "hourglass", tone: .warning)
                        }
                        if domain.isPrimary {
                            StatusPill("Primary", systemImage: "star", tone: .info)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
        .contextMenu {
            if let url = domain.url, domain.isVerified {
                Button {
                    openURL(url)
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                }
            }
            Button {
                store.copy(domain.domain)
            } label: {
                Label("Copy Domain", systemImage: "doc.on.doc")
            }
            Divider()
            Button(role: .destructive) {
                pendingDelete = domain
            } label: {
                Label("Remove…", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                pendingDelete = domain
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private func recordRow(_ record: DomainDNSRecord) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: DS.Spacing.m, verticalSpacing: DS.Spacing.xs) {
            GridRow {
                Text("Type").foregroundStyle(.secondary)
                Text(verbatim: record.type.uppercased())
            }
            GridRow {
                Text("Name").foregroundStyle(.secondary)
                Text(verbatim: record.domain)
            }
            GridRow {
                Text("Value").foregroundStyle(.secondary)
                Text(verbatim: record.value)
            }
        }
        .font(.footnote.monospaced())
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button {
                store.copy(record.value)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Copy Value"))
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func add() {
        let domain = DomainName.normalize(newDomain)
        newDomain = ""
        guard DomainName.isValid(domain) else {
            store.errorMessage = String(localized: "That doesn't look like a domain name. Enter something like www.example.com.")
            return
        }
        isAdding = true
        Task {
            defer { isAdding = false }
            do {
                let added = try await store.service.addDomain(projectId: store.project.id, domain: domain)
                store.domains.update { $0.domains.append(added) }
                expanded.insert(added.id)
            } catch {
                store.report(error)
            }
        }
    }

    private func verify(_ domain: ProjectDomain) {
        verifying.insert(domain.id)
        Task {
            defer { verifying.remove(domain.id) }
            do {
                let updated = try await store.service.verifyDomain(projectId: store.project.id, id: domain.id)
                store.domains.update { list in
                    if let index = list.domains.firstIndex(where: { $0.id == domain.id }) { list.domains[index] = updated }
                }
                if updated.isVerified {
                    store.toast = String(localized: "Domain verified")
                    expanded.remove(domain.id)
                } else {
                    store.errorMessage = String(localized: "The DNS records aren't visible yet. Check them at your domain provider and try again in a few minutes.")
                }
            } catch {
                store.report(error)
            }
        }
    }

    private func delete(_ domain: ProjectDomain) {
        Task {
            do {
                try await store.service.deleteDomain(projectId: store.project.id, id: domain.id)
                store.domains.update { $0.domains.removeAll { $0.id == domain.id } }
            } catch {
                store.report(error)
            }
        }
    }
}
