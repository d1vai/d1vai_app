import SwiftUI

/// Actions a transcript row can trigger.
struct ChatRowActions {
    var openPreview: () -> Void = {}
    var retry: (String) -> Void = { _ in }
    var selectText: (String) -> Void = { _ in }
}

/// One transcript row. Equatable so rows that did not change are not laid out again while a
/// reply streams in.
struct ChatRowView: View, Equatable {
    let row: ChatRow
    var localImages: [Data] = []
    var actions = ChatRowActions()

    static func == (lhs: ChatRowView, rhs: ChatRowView) -> Bool {
        lhs.row == rhs.row && lhs.localImages.count == rhs.localImages.count
    }

    var body: some View {
        content
            .contextMenu {
                let text = row.copyText
                if !text.isEmpty {
                    Button {
                        ChatPasteboard.copy(text)
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    ShareLink(item: text) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        actions.selectText(text)
                    } label: {
                        Label("Select Text", systemImage: "selection.pin.in.out")
                    }
                }
                if case .user(let message) = row, message.delivery == .failed {
                    Button {
                        actions.retry(message.id)
                    } label: {
                        Label("Try Again", systemImage: "arrow.clockwise")
                    }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch row {
        case .user(let message):
            UserMessageView(message: message, localImages: localImages, retry: { actions.retry(message.id) })
        case .tools(_, let calls):
            ToolGroupView(calls: calls)
        case .content(_, _, let content):
            switch content {
            case .text(let text):
                MarkdownView(text: text)
                    #if os(macOS)
                    .textSelection(.enabled)
                    #endif
            case .thinking(let text):
                ThinkingView(text: text)
            case .code(let code, let subtype):
                ToolOutputView(text: code, isError: (subtype ?? "").hasPrefix("tool_result_error"))
            case .tool(let call):
                ToolGroupView(calls: [call])
            case .result(let payload):
                ResultView(payload: payload)
            case .gitCommit(_, let message, let files):
                GitCommitCard(message: message, files: files)
            case .gitPush(_, let branch, let success, let error):
                GitPushCard(branch: branch, success: success, error: error)
            case .deployment(let status):
                DeploymentCard(status: status, openPreview: actions.openPreview)
            case .failure(let message):
                InlineBanner(verbatim: message.isEmpty ? String(localized: "The agent stopped because of an error.") : message)
            case .cancelled:
                Label("Stopped", systemImage: "stop.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case .raw(let payload):
                RawPayloadView(payload: payload)
            }
        }
    }
}

// MARK: - User

private struct UserMessageView: View {
    let message: ChatMessage
    let localImages: [Data]
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !localImages.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(localImages.enumerated()), id: \.offset) { _, data in
                        if let image = Image(chatImageData: data) {
                            thumbnail(image)
                        }
                    }
                }
            } else if !message.attachments.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.attachments, id: \.self) { url in
                        AsyncImage(url: URL(string: url)) { phase in
                            if let image = phase.image {
                                thumbnail(image)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(.quaternary)
                                    .frame(width: 84, height: 84)
                                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
                .accessibilityLabel(Text("\(message.attachments.count) images attached"))
            }

            let text = message.contents.compactMap(\.plainText).joined(separator: "\n")
            if !text.isEmpty {
                Text(verbatim: text)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    #if os(macOS)
                    .textSelection(.enabled)
                    #endif
            }

            switch message.delivery {
            case .pending?:
                Text("Sending…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .failed?:
                Button(action: retry) {
                    Label("Not sent. Try again", systemImage: "exclamationmark.circle.fill")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
            default:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 44)
    }

    private func thumbnail(_ image: Image) -> some View {
        image
            .resizable()
            .scaledToFill()
            .frame(width: 84, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityLabel(Text("Attached image"))
    }
}

// MARK: - Thinking

private struct ThinkingView: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain")
                    Text("Thinking")
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))

            if expanded {
                Text(verbatim: text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
                    }
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - Tools

/// One tool call, or several consecutive ones folded into an "N tools" group.
private struct ToolGroupView: View {
    let calls: [ToolCall]
    @State private var expanded = false

    private var running: ToolCall? { calls.last { $0.status == .processing } }
    private var failures: Int { calls.filter { $0.status == .error }.count }

    var body: some View {
        if calls.count == 1, let call = calls.first {
            ToolCallCard(call: call)
                .chatCardChrome()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "wrench.and.screwdriver")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(calls.count) tools")
                                .font(.subheadline.weight(.medium))
                            if let running {
                                Text(verbatim: [running.name, ToolSummary.subtitle(for: running)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else if failures > 0 {
                                Text("\(failures) failed")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        Spacer(minLength: 8)
                        if running != nil {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: failures > 0 ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(failures > 0 ? Color.red : Color.green)
                        }
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))

                if expanded {
                    ForEach(Array(calls.enumerated()), id: \.offset) { _, call in
                        Divider().padding(.leading, 12)
                        ToolCallCard(call: call)
                    }
                }
            }
            .chatCardChrome()
        }
    }
}

private struct ToolCallCard: View {
    let call: ToolCall
    @State private var expanded = false

    private var hasDetails: Bool {
        ToolSummary.inputText(for: call) != nil || !(call.output ?? "").isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard hasDetails else { return }
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: ToolSummary.symbol(for: call.name))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        if call.name == "output" {
                            Text("Output").font(.subheadline.weight(.medium))
                        } else {
                            Text(verbatim: call.name).font(.subheadline.weight(.medium))
                        }
                        if let subtitle = ToolSummary.subtitle(for: call) {
                            Text(verbatim: subtitle)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 8)
                    statusIcon
                    if hasDetails {
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(statusText)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let input = ToolSummary.inputText(for: call) {
                        Text("Input").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ToolOutputView(text: input, isError: false)
                    }
                    if let output = call.output, !output.isEmpty {
                        Text("Output").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ToolOutputView(text: output, isError: call.outputIsError)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch call.status {
        case .processing:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .error:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .warning:
            Image(systemName: "stop.circle.fill").foregroundStyle(.orange)
        }
    }

    private var statusText: Text {
        switch call.status {
        case .processing: return Text("Running")
        case .done: return Text("Succeeded")
        case .error: return Text("Failed")
        case .warning: return Text("Stopped")
        }
    }
}

/// Monospaced output, capped in height and in length so huge logs stay cheap to draw.
private struct ToolOutputView: View {
    let text: String
    let isError: Bool

    private static let displayLimit = 6_000

    var body: some View {
        let clipped = text.count > ToolOutputView.displayLimit
        ScrollView {
            Text(verbatim: clipped ? "…" + String(text.suffix(ToolOutputView.displayLimit)) : text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(isError ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(10)
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Git

private struct GitCommitCard: View {
    let message: String
    let files: [String]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Committed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: message.isEmpty ? "—" : message)
                        .font(.subheadline.weight(.medium))
                }
            }
            if !files.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(files.count) files changed")
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 30)

                if expanded {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(files, id: \.self) { file in
                            Text(verbatim: file)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.leading, 30)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chatCardChrome()
    }
}

private struct GitPushCard: View {
    let branch: String
    let success: Bool
    let error: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: success ? "arrow.up.circle.fill" : "exclamationmark.arrow.triangle.2.circlepath")
                .foregroundStyle(success ? Color.green : Color.red)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                if success {
                    Text("Pushed to \(branch.isEmpty ? "main" : branch)")
                        .font(.subheadline.weight(.medium))
                } else {
                    Text("Push failed")
                        .font(.subheadline.weight(.medium))
                    if let error, !error.isEmpty {
                        Text(verbatim: error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chatCardChrome()
    }
}

// MARK: - Deployment

private struct DeploymentCard: View {
    let status: DeploymentStatus
    let openPreview: () -> Void
    @State private var showDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                icon.frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.subheadline.weight(.medium))
                    if let subtitle {
                        subtitle
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                if status.phase == .succeeded {
                    Button("Open Preview", action: openPreview)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            if let detail = status.detail, !detail.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { showDetail.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("Build log")
                        Image(systemName: "chevron.right")
                            .imageScale(.small)
                            .rotationEffect(.degrees(showDetail ? 90 : 0))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 30)

                if showDetail {
                    ToolOutputView(text: detail, isError: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .chatCardChrome()
    }

    @ViewBuilder
    private var icon: some View {
        switch status.phase {
        case .started, .checking, .autoFixing:
            ProgressView().controlSize(.small)
        case .succeeded:
            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
        case .failed, .gaveUp:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private var title: Text {
        switch status.phase {
        case .started: return Text("Deploying preview…")
        case .checking: return Text("Checking the deployment…")
        case .autoFixing: return Text("Fixing build errors…")
        case .succeeded: return Text("Preview deployed")
        case .failed: return Text("Deployment failed")
        case .gaveUp: return Text("Deployment stopped after repeated failures")
        }
    }

    private var subtitle: Text? {
        switch status.phase {
        case .succeeded:
            guard let url = status.url, !url.isEmpty else { return nil }
            return Text(verbatim: url.replacingOccurrences(of: "https://", with: ""))
        case .failed:
            if let retry = status.retryCount, let max = status.maxRetries { return Text("Retrying, attempt \(retry) of \(max)") }
            if let retry = status.retryCount { return Text("Retrying, attempt \(retry)") }
            return nil
        case .checking, .autoFixing, .gaveUp:
            if let retry = status.retryCount, retry > 0 { return Text("Attempt \(retry)") }
            return nil
        case .started:
            return nil
        }
    }
}

// MARK: - Result and raw payloads

/// The closing line of a run: outcome, how long it took, and the summary when it adds something.
private struct ResultView: View {
    let payload: JSONValue

    private var failed: Bool {
        let fields = payload.fields
        if fields?["is_error"]?.boolValue == true { return true }
        return (fields?["subtype"]?.text ?? "").lowercased().contains("error")
    }

    private var duration: String? {
        guard let milliseconds = payload.fields?["duration_ms"]?.intValue, milliseconds > 0 else { return nil }
        return Duration.milliseconds(milliseconds).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let summary = ChatPayloadParser.resultText(payload)
            if !summary.isEmpty {
                MarkdownView(text: summary)
            }
            HStack(spacing: 6) {
                Image(systemName: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(failed ? Color.red : Color.green)
                failed ? Text("Finished with errors") : Text("Done")
                if let duration {
                    Text(verbatim: "· \(duration)")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct RawPayloadView: View {
    let payload: JSONValue
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "curlybraces")
                    Text("Details")
                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                ToolOutputView(text: payload.prettyJSON, isError: false)
            }
        }
    }
}

// MARK: - Shared chrome

extension View {
    /// The rounded bordered container shared by tool, git and deployment cards.
    func chatCardChrome() -> some View {
        background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).strokeBorder(.quaternary)
            }
    }
}

/// Shown at the end of the transcript while the agent is working.
struct WorkingIndicator: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Working…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
