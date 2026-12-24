import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The input area: limit notice, queued prompts, attachments, the text field, the model menu and
/// the send / stop button.
struct ChatComposer: View {
    @Bindable var store: ChatStore

    @FocusState private var focused: Bool
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var dropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            if store.hoursExhausted {
                WorkspaceLimitCard()
            }
            if let notice = store.contextNotice {
                contextNotice(notice)
            }
            if !store.outbox.isEmpty {
                OutboxList(store: store)
            }
            field
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.top, DS.Spacing.s)
        .padding(.bottom, DS.Spacing.s)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: photoItems) {
            let items = photoItems
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { attach(data) }
                }
            }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { attach(data) }
            }
        }
    }

    private func contextNotice(_ notice: ContextHandoff.Notice) -> some View {
        Group {
            switch notice {
            case .carried: Text("Earlier conversation carried over")
            case .condensed: Text("Earlier conversation carried over; older parts were condensed")
            case .dropped: Text("Earlier conversation could not be carried over to this message")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.attachments) { attachment in
                            AttachmentThumbnail(attachment: attachment) { store.removeAttachment(attachment.id) }
                        }
                    }
                    .padding(.top, 4)
                }
            }

            TextField(text: $store.draft, prompt: placeholder, axis: .vertical) {
                Text("Message")
            }
            .textFieldStyle(.plain)
            .lineLimit(1...8)
            .focused($focused)
            .disabled(!store.canCompose)
            #if os(macOS)
            .onSubmit { store.send() }
            #endif

            HStack(spacing: 10) {
                attachMenu
                modelMenu
                Spacer(minLength: 0)
                sendButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(dropTargeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), lineWidth: dropTargeted ? 2 : 1)
        }
        .onDrop(of: [.image, .fileURL], isTargeted: $dropTargeted) { providers in
            guard store.canCompose else { return false }
            handleDrop(providers)
            return true
        }
        #if os(macOS)
        .onPasteCommand(of: [.image, .png, .tiff, .jpeg]) { providers in
            handleDrop(providers)
        }
        #endif
    }

    private var placeholder: Text {
        store.canCompose
            ? Text("Describe what to build or change…")
            : Text("Sending is paused until your hours reset or you upgrade.")
    }

    private var attachMenu: some View {
        Menu {
            Button {
                showPhotoPicker = true
            } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            Button {
                showFileImporter = true
            } label: {
                Label("Choose File…", systemImage: "folder")
            }
            #if os(macOS)
            Button {
                if let data = ChatPasteboard.imageData() { attach(data) }
            } label: {
                Label("Paste Image", systemImage: "doc.on.clipboard")
            }
            #endif
        } label: {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
                .expandedHitArea(8)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!store.canCompose || store.attachments.count >= 4)
        .accessibilityLabel(Text("Attach image"))
    }

    private var modelMenu: some View {
        Menu {
            Picker(selection: Binding(get: { store.engine }, set: { store.selectEngine($0) })) {
                Label("Fast", systemImage: "bolt").tag(ChatEngine.claude)
                Label("Deep Thinking", systemImage: "brain").tag(ChatEngine.codex)
            } label: {
                Text("Mode")
            }
            .pickerStyle(.inline)

            if !store.models.isEmpty {
                Picker(selection: Binding(get: { store.selectedModelID }, set: { store.selectModel($0) })) {
                    ForEach(store.models) { model in
                        if model.isFreeTier {
                            Text("\(model.displayName) (Free)").tag(model.id)
                        } else {
                            Text(verbatim: model.displayName).tag(model.id)
                        }
                    }
                } label: {
                    Text("Model")
                }
                .pickerStyle(.inline)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: store.engine == .claude ? "bolt" : "brain")
                    .imageScale(.small)
                if let model = store.selectedModel {
                    Text(verbatim: model.displayName)
                } else {
                    store.engine == .claude ? Text("Fast") : Text("Deep Thinking")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
            }
            .font(.footnote)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .expandedHitArea(8)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(.secondary)
        .disabled(!store.canCompose)
        .accessibilityLabel(Text("Model and mode"))
    }

    @ViewBuilder
    private var sendButton: some View {
        if store.canStop {
            Button {
                store.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(store.isStopping ? 0.35 : 0.85), in: Circle())
                    .expandedHitArea(7)
            }
            .buttonStyle(.plain)
            .disabled(store.isStopping)
            .keyboardShortcut(".", modifiers: .command)
            .accessibilityLabel(Text("Stop generating"))
            .help(Text("Stop generating"))
        } else if store.isSending {
            ProgressView()
                .controlSize(.small)
                .frame(width: 30, height: 30)
        } else {
            Button {
                store.send()
                #if os(iOS)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
            } label: {
                Image(systemName: "arrow.up")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(store.canSend ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.secondary.opacity(0.35)), in: Circle())
                    .expandedHitArea(7)
            }
            .buttonStyle(.plain)
            .disabled(!store.canSend)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityLabel(Text("Send"))
            .help(Text("Send (⌘Return)"))
        }
    }

    private func attach(_ data: Data) {
        guard let prepared = ChatImagePreparer.prepare(data) else { return }
        store.addAttachment(data: prepared, filename: "image-\(Int(Date().timeIntervalSince1970 * 1000)).jpg", contentType: "image/jpeg")
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in attach(data) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
                          let data = try? Data(contentsOf: url) else { return }
                    Task { @MainActor in attach(data) }
                }
            }
        }
    }
}

private struct AttachmentThumbnail: View {
    let attachment: ChatAttachment
    let remove: () -> Void

    var body: some View {
        Group {
            if let image = Image(chatImageData: attachment.data) {
                image.resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .frame(width: 60, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.body)
                    .expandedHitArea(10)
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .accessibilityLabel(Text("Remove image"))
        }
        .accessibilityLabel(Text("Attached image"))
    }
}

/// Shrinks picked images before upload: at most 1600 px on the long side, JPEG.
enum ChatImagePreparer {
    static func prepare(_ data: Data, maxPixel: Int = 1600) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
