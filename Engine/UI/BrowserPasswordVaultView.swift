#if canImport(SwiftUI)
import SwiftUI

public struct BrowserPasswordVaultView: View {
    @ObservedObject var passwordManager: BrowserPasswordManager
    public var onOpenWebsite: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var searchText: String = ""
    @State private var selectedFilter: BrowserVaultFilter = .all
    @State private var editingCredential: BrowserSavedCredential?
    @State private var isAddingCredential: Bool = false
    @State private var isShowingGenerator: Bool = false
    @State private var copiedBanner: String?

    public init(
        passwordManager: BrowserPasswordManager,
        onOpenWebsite: ((URL) -> Void)? = nil
    ) {
        self.passwordManager = passwordManager
        self.onOpenWebsite = onOpenWebsite
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                if passwordManager.isAppInBackground {
                    backgroundPrivacyOverlay
                } else if !passwordManager.isUnlocked {
                    lockedVaultView
                } else {
                    vaultContent
                }
            }
            .navigationTitle("Passwords")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if passwordManager.isUnlocked {
                        Button {
                            isShowingGenerator = true
                        } label: {
                            Image(systemName: "wand.and.stars")
                        }
                        .accessibilityLabel("Password Generator")

                        Button {
                            isAddingCredential = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add Password")
                    }
                }
            }
        }
        .task {
            // Always require fresh authentication when opening the Passwords page.
            passwordManager.lockVault()
            _ = await passwordManager.authenticate(reason: "Unlock saved passwords")
        }
        .onDisappear {
            editingCredential = nil
            isAddingCredential = false
            isShowingGenerator = false
            passwordManager.lockVault()
        }
        .onChange(of: scenePhase) { newPhase in
            switch newPhase {
            case .background:
                editingCredential = nil
                isAddingCredential = false
                isShowingGenerator = false
                passwordManager.handleSceneBackgrounded()
            case .active:
                passwordManager.handleSceneForegrounded()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .sheet(isPresented: $isAddingCredential) {
            BrowserCredentialEditorSheet(
                passwordManager: passwordManager,
                existing: nil
            )
        }
        .sheet(item: $editingCredential) { cred in
            BrowserCredentialEditorSheet(
                passwordManager: passwordManager,
                existing: cred,
                onOpenWebsite: { url in
                    editingCredential = nil
                    dismiss()
                    onOpenWebsite?(url)
                }
            )
        }
        .sheet(isPresented: $isShowingGenerator) {
            BrowserPasswordGeneratorView(passwordManager: passwordManager)
        }
    }

    private var lockedVaultView: some View {
        VStack(spacing: 16) {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 76, height: 76)
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.accentColor)
                }

                VStack(spacing: 6) {
                    Text("Passwords Locked")
                        .font(.title3.weight(.bold))
                    Text("Authenticate with Face ID or Touch ID to view your saved credentials.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let error = passwordManager.lastAuthError {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task {
                        _ = await passwordManager.authenticate(reason: "Unlock saved passwords")
                    }
                } label: {
                    Label("Unlock with Biometrics", systemImage: "faceid")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 11)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(PasswordVaultGlassCardModifier())
            .padding(.horizontal, 24)
        }
    }

    private var backgroundPrivacyOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 38))
                .foregroundColor(.secondary)
            Text("Passwords Hidden")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .padding(28)
        .modifier(PasswordVaultGlassCardModifier())
        .padding(.horizontal, 32)
    }

    private var vaultContent: some View {
        let items = passwordManager.filteredCredentials(searchText: searchText, filter: selectedFilter)
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                Picker("Filter", selection: $selectedFilter) {
                    ForEach(BrowserVaultFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if items.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(width: 64, height: 64)
                            Image(systemName: "key.fill")
                                .font(.system(size: 28))
                                .foregroundColor(.secondary)
                        }
                        Text(searchText.isEmpty ? "No Saved Passwords" : "No Matching Passwords")
                            .font(.headline)
                        Text("Save logins from the browser or tap + to add a credential.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .modifier(PasswordVaultGlassCardModifier())
                    .padding(.horizontal, 24)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(items) { cred in
                                credentialCard(cred)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 32)
                    }
                }
            }

            if let copiedBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(copiedBanner)
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .liquidGlassCapsule()
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .searchable(text: $searchText, prompt: "Search websites or usernames")
    }

    private func credentialCard(_ cred: BrowserSavedCredential) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: 42, height: 42)
                Text(String(cred.websiteName.prefix(1)).uppercased())
                    .font(.headline.weight(.bold))
                    .foregroundColor(.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(cred.websiteName)
                    .font(.headline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(cred.username)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text("••••••••")
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.8))
            }

            Spacer(minLength: 4)

            Button {
                passwordManager.copyToClipboard(cred.password, isSensitive: true)
                showCopied("Password copied (clears in \(Int(passwordManager.clipboardClearDelaySeconds))s)")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy Password")

            Button {
                guard passwordManager.isUnlocked else { return }
                editingCredential = cred
            } label: {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 34, height: 34)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit Credential")
        }
        .padding(14)
        .modifier(PasswordVaultGlassCardModifier())
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {
            guard passwordManager.isUnlocked else { return }
            editingCredential = cred
        }
        .contextMenu {
            Button {
                guard passwordManager.isUnlocked else { return }
                passwordManager.copyToClipboard(cred.password, isSensitive: true)
                showCopied("Password copied (clears in \(Int(passwordManager.clipboardClearDelaySeconds))s)")
            } label: {
                Label("Copy Password", systemImage: "doc.on.doc")
            }
            Button {
                guard passwordManager.isUnlocked else { return }
                editingCredential = cred
            } label: {
                Label("Edit Credential", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive) {
                guard passwordManager.isUnlocked else { return }
                _ = passwordManager.deleteCredential(id: cred.id)
            } label: {
                Label("Delete Password", systemImage: "trash")
            }
        }
    }

    private func showCopied(_ message: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            copiedBanner = message
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if copiedBanner == message {
                withAnimation(.easeOut(duration: 0.2)) {
                    copiedBanner = nil
                }
            }
        }
    }
}

public struct BrowserCredentialEditorSheet: View {
    @ObservedObject var passwordManager: BrowserPasswordManager
    let existing: BrowserSavedCredential?
    var onOpenWebsite: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var websiteName: String = ""
    @State private var urlString: String = "https://"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var notes: String = ""
    @State private var isPasswordVisible: Bool = false
    @State private var isShowingGenerator: Bool = false

    public init(
        passwordManager: BrowserPasswordManager,
        existing: BrowserSavedCredential?,
        onOpenWebsite: ((URL) -> Void)? = nil
    ) {
        self.passwordManager = passwordManager
        self.existing = existing
        self.onOpenWebsite = onOpenWebsite
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Website Card
                        VStack(alignment: .leading, spacing: 10) {
                            cardHeader("Website", systemImage: "globe", tint: .blue)
                            styledField("Website Name", text: $websiteName)
                            TextField("https://example.com", text: $urlString)
                                .font(.subheadline)
                                #if os(iOS)
                                .keyboardType(.URL)
                                .autocapitalization(.none)
                                #endif
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .padding(16)
                        .modifier(PasswordVaultGlassCardModifier())

                        // Credentials Card
                        VStack(alignment: .leading, spacing: 10) {
                            cardHeader("Credentials", systemImage: "key.fill", tint: .accentColor)
                            TextField("Username or Email", text: $username)
                                .font(.subheadline)
                                #if os(iOS)
                                .autocapitalization(.none)
                                #endif
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            HStack(spacing: 8) {
                                Group {
                                    if isPasswordVisible {
                                        TextField("Password", text: $password)
                                    } else {
                                        SecureField("Password", text: $password)
                                    }
                                }
                                .font(.subheadline)

                                Button {
                                    isPasswordVisible.toggle()
                                } label: {
                                    Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                        .frame(width: 30, height: 30)
                                        .background(Color.primary.opacity(0.06), in: Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 6)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            Button {
                                isShowingGenerator = true
                            } label: {
                                Label("Generate Strong Password", systemImage: "wand.and.stars")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.accentColor)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .modifier(PasswordVaultGlassCardModifier())

                        // Notes Card
                        VStack(alignment: .leading, spacing: 10) {
                            cardHeader("Notes", systemImage: "note.text", tint: .orange)
                            styledField("Optional notes", text: $notes)
                        }
                        .padding(16)
                        .modifier(PasswordVaultGlassCardModifier())

                        if let existing {
                            VStack(alignment: .leading, spacing: 10) {
                                cardHeader("Metadata", systemImage: "info.circle", tint: .secondary)
                                HStack {
                                    Text("Created")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(existing.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)
                                }
                                HStack {
                                    Text("Updated")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(existing.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)
                                }
                                if let url = URL(string: existing.origin), let onOpenWebsite {
                                    Divider().opacity(0.5)
                                    Button {
                                        onOpenWebsite(url)
                                    } label: {
                                        Label("Open Website", systemImage: "safari")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                            .modifier(PasswordVaultGlassCardModifier())

                            Button(role: .destructive) {
                                _ = passwordManager.deleteCredential(id: existing.id)
                                dismiss()
                            } label: {
                                Label("Delete Password", systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.red.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(existing == nil ? "New Password" : "Edit Password")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty || URL(string: urlString)?.host == nil)
                }
            }
            .onAppear {
                if let existing {
                    websiteName = existing.websiteName
                    urlString = existing.origin
                    username = existing.username
                    password = existing.password
                    notes = existing.notes ?? ""
                }
            }
            .sheet(isPresented: $isShowingGenerator) {
                BrowserPasswordGeneratorView(passwordManager: passwordManager) { generated in
                    password = generated
                    isPasswordVisible = true
                }
            }
        }
    }

    private func cardHeader(_ title: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption2.weight(.bold))
                .foregroundColor(tint)
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundColor(.secondary)
        }
    }

    private func styledField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func save() {
        guard let url = URL(string: urlString) else { return }
        if var existing {
            existing.websiteName = websiteName.isEmpty ? (url.host ?? existing.host) : websiteName
            existing.origin = BrowserCredentialMatcher.normalizedOrigin(for: url) ?? existing.origin
            existing.host = url.host ?? existing.host
            existing.username = username
            existing.password = password
            existing.notes = notes.isEmpty ? nil : notes
            _ = passwordManager.updateCredential(existing)
        } else {
            _ = passwordManager.saveCredential(
                websiteName: websiteName,
                url: url,
                username: username,
                password: password,
                notes: notes.isEmpty ? nil : notes
            )
        }
        dismiss()
    }
}

public struct BrowserPasswordGeneratorView: View {
    @ObservedObject var passwordManager: BrowserPasswordManager
    public var onUsePassword: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var options = BrowserPasswordGeneratorOptions()
    @State private var generatedPassword: String = ""
    @State private var copied: Bool = false

    public init(
        passwordManager: BrowserPasswordManager,
        onUsePassword: ((String) -> Void)? = nil
    ) {
        self.passwordManager = passwordManager
        self.onUsePassword = onUsePassword
    }

    public var body: some View {
        let strength = BrowserPasswordGenerator.estimateStrength(generatedPassword)
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Generated Password Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text("GENERATED PASSWORD")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            Text(generatedPassword)
                                .font(.system(.body, design: .monospaced).weight(.medium))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            HStack {
                                Text("Strength: \(strength.label)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(strengthColor(strength.strength))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(strengthColor(strength.strength).opacity(0.14), in: Capsule())
                                Spacer()
                                Text("\(Int(strength.entropyBits)) bits")
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }

                            HStack(spacing: 10) {
                                Button {
                                    regenerate()
                                } label: {
                                    Label("Regenerate", systemImage: "arrow.clockwise")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    passwordManager.copyToClipboard(generatedPassword, isSensitive: true)
                                    copied = true
                                } label: {
                                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(Color.primary.opacity(0.07), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            if let onUsePassword {
                                Button {
                                    onUsePassword(generatedPassword)
                                    dismiss()
                                } label: {
                                    Label("Use Password", systemImage: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(Color.accentColor, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                        .modifier(PasswordVaultGlassCardModifier())

                        // Options Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text("OPTIONS")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            Toggle("Passphrase (words)", isOn: $options.usePassphrase)
                                .font(.subheadline)

                            Divider().opacity(0.5)

                            if options.usePassphrase {
                                Stepper("Words: \(options.passphraseWordCount)", value: $options.passphraseWordCount, in: 3...8)
                                    .font(.subheadline)
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Length")
                                            .font(.subheadline)
                                        Spacer()
                                        Text("\(options.length) chars")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.accentColor)
                                            .monospacedDigit()
                                    }
                                    Slider(
                                        value: Binding(
                                            get: { Double(options.length) },
                                            set: { options.length = Int($0) }
                                        ),
                                        in: Double(BrowserPasswordGeneratorOptions.minimumLength)...Double(BrowserPasswordGeneratorOptions.maximumLength),
                                        step: 1
                                    )
                                }
                                Divider().opacity(0.5)
                                Toggle("Uppercase (A-Z)", isOn: $options.includeUppercase)
                                    .font(.subheadline)
                                Toggle("Lowercase (a-z)", isOn: $options.includeLowercase)
                                    .font(.subheadline)
                                Toggle("Numbers (0-9)", isOn: $options.includeNumbers)
                                    .font(.subheadline)
                                Toggle("Special Characters (!@#$...)", isOn: $options.includeSpecialCharacters)
                                    .font(.subheadline)
                                Toggle("Exclude Ambiguous (0, O, 1, l, I)", isOn: $options.excludeAmbiguousCharacters)
                                    .font(.subheadline)
                            }
                        }
                        .padding(16)
                        .modifier(PasswordVaultGlassCardModifier())
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Password Generator")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { regenerate() }
            .onChange(of: options) { _ in regenerate() }
        }
    }

    private func regenerate() {
        copied = false
        generatedPassword = BrowserPasswordGenerator.generate(options: options)
    }

    private func strengthColor(_ strength: BrowserPasswordStrength) -> Color {
        switch strength {
        case .weak: return .red
        case .fair: return .orange
        case .good: return .yellow
        case .strong: return .green
        case .veryStrong: return .mint
        }
    }
}

private struct PasswordVaultGlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
