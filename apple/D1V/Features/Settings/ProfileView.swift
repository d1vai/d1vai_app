import PhotosUI
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// View and edit the profile: photo, company details, email, password, and account deletion.
struct ProfileView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth

    @State private var original: UserProfile?
    @State private var draft = UserProfile()
    @State private var loadError: APIError?
    @State private var photoItem: PhotosPickerItem?
    @State private var isUploading = false
    @State private var isSaving = false
    @State private var sheet: ProfileSheet?
    @State private var errorMessage: String?

    private enum ProfileSheet: String, Identifiable {
        case email, password, delete
        var id: String { rawValue }
    }

    private var hasChanges: Bool {
        guard let original else { return false }
        return !draft.changes(from: original).isEmpty
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: DS.Spacing.l) {
                    ZStack {
                        UserAvatar(url: draft.picture.isEmpty ? (auth.user?.picture ?? "") : draft.picture,
                                   name: auth.user?.displayName ?? "", size: 72)
                        if isUploading {
                            Circle().fill(.ultraThinMaterial).frame(width: 72, height: 72)
                            ProgressView()
                        }
                    }
                    VStack(alignment: .leading, spacing: DS.Spacing.s) {
                        Text(verbatim: auth.user?.displayName ?? "")
                            .font(.headline)
                        PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                            Text("Change Photo")
                        }
                        .disabled(isUploading || original == nil)
                    }
                }
                .padding(.vertical, DS.Spacing.xs)
            }

            Section {
                LabeledContent("Email") {
                    Text(verbatim: auth.user?.email ?? "—")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Button(hasEmail ? "Change Email…" : "Add Email…") { sheet = .email }
                Button("Set Password…") { sheet = .password }
                    .disabled(!hasEmail)
            } header: {
                Text("Sign-in")
            } footer: {
                if !hasEmail {
                    Text("Add an email address to set a password.")
                } else {
                    Text("A password lets you sign in with your email on any device.")
                }
            }

            Section {
                field("Company name", text: $draft.companyName)
                field("Website", text: $draft.companyWebsite)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                field("Industry", text: $draft.industry)
            } header: {
                Text("Company")
            } footer: {
                if let loadError {
                    Text(verbatim: loadError.userMessage).foregroundStyle(.red)
                }
            }
            .disabled(original == nil || isSaving)

            #if os(macOS)
            Section {
                HStack {
                    Spacer()
                    Button("Save Changes") { save() }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!hasChanges || isSaving)
                }
            }
            #endif

            Section {
                Button("Delete Account…", role: .destructive) { sheet = .delete }
            } footer: {
                Text("Permanently deletes your account, projects and data.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
        .inlineNavigationTitle()
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Save") { save() }
                        .disabled(!hasChanges)
                }
            }
        }
        #endif
        .task { await load() }
        .onChange(of: photoItem) { _, item in
            if let item { upload(item) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .email: ChangeEmailSheet(hasEmail: hasEmail)
            case .password: SetPasswordSheet()
            case .delete: DeleteAccountView()
            }
        }
        .errorAlert("Something Went Wrong", message: $errorMessage)
    }

    private var hasEmail: Bool { !(auth.user?.email ?? "").isEmpty }

    /// A labeled text field: iOS forms show only the placeholder, which disappears once filled in.
    @ViewBuilder
    private func field(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        #if os(iOS)
        LabeledContent(title) {
            TextField(title, text: text)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
        }
        #else
        TextField(title, text: text)
        #endif
    }

    private func load() async {
        #if DEBUG
        if DemoRoute.current == "delete", DemoRoute.once("delete-sheet") { sheet = .delete }
        #endif
        guard original == nil else { return }
        do {
            let profile = try await environment.account.profile()
            original = profile
            draft = profile
            loadError = nil
        } catch {
            let apiError = error.asAPIError
            if !apiError.isCancelled { loadError = apiError }
        }
    }

    private func save() {
        guard let original else { return }
        let changes = draft.changes(from: original)
        guard !changes.isEmpty else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await environment.account.updateProfile(changes)
                self.original = draft
                try? await auth.refreshUser()
                Haptics.success()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }

    private func upload(_ item: PhotosPickerItem) {
        isUploading = true
        Task {
            defer {
                isUploading = false
                photoItem = nil
            }
            do {
                guard let raw = try await item.loadTransferable(type: Data.self),
                      let jpeg = AvatarImage.jpeg(from: raw) else {
                    errorMessage = String(localized: "That photo couldn't be read. Try another one.")
                    return
                }
                let url = try await environment.account.uploadPicture(data: jpeg, filename: "avatar.jpg", contentType: "image/jpeg")
                try await environment.account.updateProfile(["picture": url])
                draft.picture = url
                original?.picture = url
                try? await auth.refreshUser()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// Scales a picked photo down and re-encodes it as JPEG before upload.
enum AvatarImage {
    static let maxDimension: CGFloat = 768

    static func jpeg(from data: Data) -> Data? {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        let scale = min(1, maxDimension / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: 0.85)
        #else
        guard let image = NSImage(data: data), let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = CGFloat(source.width), height = CGFloat(source.height)
        let scale = min(1, maxDimension / max(width, height, 1))
        let size = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.draw(source, in: CGRect(origin: .zero, size: size))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        #endif
    }
}

/// Changes (or adds) the account's email address with a code sent to the new address.
struct ChangeEmailSheet: View {
    let hasEmail: Bool

    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var code = ""
    @State private var codeSentTo: String?
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailLooksValid: Bool { trimmedEmail.contains("@") && trimmedEmail.contains(".") }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("New email address", text: $email)
                        .textContentType(.emailAddress)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .disabled(codeSentTo != nil)
                    if codeSentTo == nil {
                        Button("Send Code") { sendCode() }
                            .disabled(!emailLooksValid || isWorking)
                    }
                } footer: {
                    if let codeSentTo {
                        Text("We sent a code to \(codeSentTo).")
                    }
                }
                if codeSentTo != nil {
                    Section {
                        TextField("Verification code", text: $code)
                            .textContentType(.oneTimeCode)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button("Use a Different Address") {
                            codeSentTo = nil
                            code = ""
                        }
                    }
                }
                if let errorMessage {
                    Section { InlineBanner(verbatim: errorMessage) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(hasEmail ? "Change Email" : "Add Email")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirm") { confirm() }
                        .disabled(codeSentTo == nil || code.trimmingCharacters(in: .whitespaces).count < 4 || isWorking)
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 320)
        #endif
    }

    private func sendCode() {
        run {
            try await environment.account.sendEmailCode(to: trimmedEmail, hasEmail: hasEmail)
            codeSentTo = trimmedEmail
        }
    }

    private func confirm() {
        guard let address = codeSentTo else { return }
        run {
            try await environment.account.confirmEmail(address, code: code.trimmingCharacters(in: .whitespaces), hasEmail: hasEmail)
            try? await auth.refreshUser()
            Haptics.success()
            dismiss()
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// Sets a new password for email sign-in.
struct SetPasswordSheet: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmation = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    static let minimumLength = 8

    private var isValid: Bool {
        password.count >= SetPasswordSheet.minimumLength && password == confirmation
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("New password", text: $password)
                        .textContentType(.newPassword)
                    SecureField("Confirm password", text: $confirmation)
                        .textContentType(.newPassword)
                } footer: {
                    if !confirmation.isEmpty, password != confirmation {
                        Text("The passwords don't match.").foregroundStyle(.red)
                    } else {
                        Text("Use at least \(SetPasswordSheet.minimumLength) characters.")
                    }
                }
                if let errorMessage {
                    Section { InlineBanner(verbatim: errorMessage) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Set Password")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!isValid || isWorking)
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: 260)
        #endif
    }

    private func save() {
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await environment.account.setPassword(password)
                Haptics.success()
                dismiss()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}

/// Permanent account deletion: an emailed code, a typed confirmation word, then a final confirmation.
struct DeleteAccountView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(AuthStore.self) private var auth
    @Environment(MembershipStore.self) private var membership
    @Environment(\.dismiss) private var dismiss

    @State private var codeSent = false
    @State private var code = ""
    @State private var confirmationWord = ""
    @State private var isWorking = false
    @State private var confirmFinal = false
    @State private var errorMessage: String?

    /// The word the user must type. Not translated, so it reads the same in every language.
    static let requiredWord = "DELETE"

    private var hasEmail: Bool { !(auth.user?.email ?? "").isEmpty }

    private var canDelete: Bool {
        codeSent && code.trimmingCharacters(in: .whitespaces).count >= 4
            && confirmationWord.trimmingCharacters(in: .whitespaces).uppercased() == DeleteAccountView.requiredWord
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text("Deleting your account permanently removes your projects, their databases and deployments, your wallet credit and your profile. This can't be undone.")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    if membership.plan != .free, membership.membership?.source == "subscription" {
                        Label {
                            Text("Deleting your account doesn't cancel a subscription. Cancel it first so you aren't charged again.")
                        } icon: {
                            Image(systemName: "creditcard.trianglebadge.exclamationmark").foregroundStyle(.orange)
                        }
                    }
                }

                if !hasEmail {
                    Section {
                        Text("Add an email address in Profile first. The confirmation code is sent there.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        Button(codeSent ? "Send a New Code" : "Email Me a Confirmation Code") { sendCode() }
                            .disabled(isWorking)
                    } footer: {
                        if codeSent, let email = auth.user?.email {
                            Text("We sent a code to \(email).")
                        }
                    }
                    if codeSent {
                        Section {
                            TextField("Confirmation code", text: $code)
                                .textContentType(.oneTimeCode)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                            TextField(text: $confirmationWord) {
                                Text(verbatim: DeleteAccountView.requiredWord)
                            }
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            #endif
                            .autocorrectionDisabled()
                        } footer: {
                            Text("Type \(DeleteAccountView.requiredWord) to confirm.")
                        }
                        Section {
                            Button("Delete Account Permanently", role: .destructive) { confirmFinal = true }
                                .disabled(!canDelete || isWorking)
                        }
                    }
                }

                if let errorMessage {
                    Section { InlineBanner(verbatim: errorMessage) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Delete Account")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isWorking)
                }
            }
            .interactiveDismissDisabled(isWorking)
            .confirmationDialog("Delete your account?", isPresented: $confirmFinal, titleVisibility: .visible) {
                Button("Delete Account", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your account and everything in it will be deleted right away. This can't be undone.")
            }
        }
        #if os(macOS)
        .frame(width: 480, height: 460)
        #endif
    }

    private func sendCode() {
        run {
            try await environment.account.sendDeleteAccountCode()
            codeSent = true
        }
    }

    private func deleteAccount() {
        run {
            try await environment.account.deleteAccount(code: code.trimmingCharacters(in: .whitespaces))
            dismiss()
            auth.signOut()
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch {
                let apiError = error.asAPIError
                if !apiError.isCancelled { errorMessage = apiError.userMessage }
            }
        }
    }
}
