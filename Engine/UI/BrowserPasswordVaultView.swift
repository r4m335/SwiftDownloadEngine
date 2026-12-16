#if canImport(SwiftUI)
import SwiftUI

public struct BrowserPasswordVaultView: View {
    @ObservedObject var passwordManager: BrowserPasswordManager
    public var onOpenWebsite: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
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
                if passwordManager.isAppInBackground {
                    backgroundPrivacyOverlay
                } else if !passwordManager.isUnlocked {
                    lockedVaultView
                } else {
                    vaultContent
                }
            }
            .navigationTitle("Passwords")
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
            if !passwordManager.isUnlocked {
                _ = await passwordManager.authenticate(reason: "Unlock saved passwords")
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
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 48))
                .foregroundColor(.accentColor)
            Text("Passwords Locked")
                .font(.title2.bold())
            Text("Authenticate with Face ID or Touch ID to view your saved credentials.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let error = passwordManager.lastAuthError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }
            Button {
                Task {
                    _ = await passwordManager.authenticate(reason: "Unlock saved passwords")
                }
            } label: {
                Label("Unlock with Biometrics", systemImage: "faceid")
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var backgroundPrivacyOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 44))
                .foregroundColor(.secondary)
            Text("Passwords Hidden")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var vaultContent: some View {
        let items = passwordManager.filteredCredentials(searchText: searchText, filter: selectedFilter)
        return VStack(spacing: 0) {
            Picker("Filter", selection: $selectedFilter) {
                ForEach(BrowserVaultFilter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if let copiedBanner {
                Text(copiedBanner)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.bottom, 4)
            }

            if items.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "key.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.secondary)
                    Text(searchText.isEmpty ? "No Saved Passwords" : "No Matching Passwords")
                        .font(.headline)
                    Text("Save logins from the browser or tap + to add a credential.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                    Spacer()
                }
            } else {
                List {
                    ForEach(items) { cred in
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(Color.accentColor.opacity(0.15))
                                    .frame(width: 36, height: 36)
                                Text(String(cred.websiteName.prefix(1)).uppercased())
                                    .font(.headline)
                                    .foregroundColor(.accentColor)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(cred.websiteName)
                                    .font(.headline)
                                Text(cred.username)
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                Text("••••••••")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button {
                                passwordManager.copyToClipboard(cred.password, isSensitive: true)
                                showCopied("Password copied (clears in \(Int(passwordManager.clipboardClearDelaySeconds))s)")
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Copy Password")

                            Button {
                                editingCredential = cred
                            } label: {
                                Image(systemName: "pencil.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Edit Credential")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            editingCredential = cred
                        }
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            _ = passwordManager.deleteCredential(id: items[index].id)
                        }
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
            }
        }
        .searchable(text: $searchText, prompt: "Search websites or usernames")
    }

    private func showCopied(_ message: String) {
        copiedBanner = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if copiedBanner == message {
                copiedBanner = nil
            }
        }
    }
}

public struct BrowserCredentialEditorSheet: View {
    @ObservedObject var passwordManager: BrowserPasswordManager
    let existing: BrowserSavedCredential?
    var onOpenWebsite: ((URL) -> Void)?

    @Environment(\.dismiss) private var dismiss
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
            Form {
                Section("Website") {
                    TextField("Website Name", text: $websiteName)
                    TextField("https://example.com", text: $urlString)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        #endif
                }

                Section("Credentials") {
                    TextField("Username or Email", text: $username)
                        #if os(iOS)
                        .autocapitalization(.none)
                        #endif

                    HStack {
                        if isPasswordVisible {
                            TextField("Password", text: $password)
                        } else {
                            SecureField("Password", text: $password)
                        }
                        Button {
                            isPasswordVisible.toggle()
                        } label: {
                            Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                    }

                    Button {
                        isShowingGenerator = true
                    } label: {
                        Label("Generate Strong Password", systemImage: "wand.and.stars")
                    }
                }

                Section("Notes") {
                    TextField("Optional notes", text: $notes)
                }

                if let existing {
                    Section("Metadata") {
                        HStack {
                            Text("Created")
                            Spacer()
                            Text(existing.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundColor(.secondary)
                        }
                        HStack {
                            Text("Updated")
                            Spacer()
                            Text(existing.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundColor(.secondary)
                        }
                        if let url = URL(string: existing.origin), let onOpenWebsite {
                            Button {
                                onOpenWebsite(url)
                            } label: {
                                Label("Open Website", systemImage: "safari")
                            }
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            _ = passwordManager.deleteCredential(id: existing.id)
                            dismiss()
                        } label: {
                            Text("Delete Password")
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Password" : "Edit Password")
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
            Form {
                Section("Generated Password") {
                    Text(generatedPassword)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)

                    HStack {
                        Text("Strength: \(strength.label)")
                            .font(.subheadline)
                            .foregroundColor(strengthColor(strength.strength))
                        Spacer()
                        Text("\(Int(strength.entropyBits)) bits")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    HStack(spacing: 16) {
                        Button {
                            regenerate()
                        } label: {
                            Label("Regenerate", systemImage: "arrow.clockwise")
                        }
                        Spacer()
                        Button {
                            passwordManager.copyToClipboard(generatedPassword, isSensitive: true)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }

                    if let onUsePassword {
                        Button {
                            onUsePassword(generatedPassword)
                            dismiss()
                        } label: {
                            Label("Use Password", systemImage: "checkmark.circle.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Section("Options") {
                    Toggle("Passphrase (words)", isOn: $options.usePassphrase)

                    if options.usePassphrase {
                        Stepper("Words: \(options.passphraseWordCount)", value: $options.passphraseWordCount, in: 3...8)
                    } else {
                        VStack(alignment: .leading) {
                            Text("Length: \(options.length) characters")
                            Slider(
                                value: Binding(
                                    get: { Double(options.length) },
                                    set: { options.length = Int($0) }
                                ),
                                in: Double(BrowserPasswordGeneratorOptions.minimumLength)...Double(BrowserPasswordGeneratorOptions.maximumLength),
                                step: 1
                            )
                        }
                        Toggle("Uppercase (A-Z)", isOn: $options.includeUppercase)
                        Toggle("Lowercase (a-z)", isOn: $options.includeLowercase)
                        Toggle("Numbers (0-9)", isOn: $options.includeNumbers)
                        Toggle("Special Characters (!@#$...)", isOn: $options.includeSpecialCharacters)
                        Toggle("Exclude Ambiguous (0, O, 1, l, I)", isOn: $options.excludeAmbiguousCharacters)
                    }
                }
            }
            .navigationTitle("Password Generator")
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
#endif
