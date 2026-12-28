#if canImport(SwiftUI)
import SwiftUI

public struct BrowserTranslationPromptBanner: View {
    let prompt: BrowserTranslationPromptState
    let onTranslate: () -> Void
    let onDismiss: () -> Void
    let onNeverTranslateLanguage: () -> Void

    public init(
        prompt: BrowserTranslationPromptState,
        onTranslate: @escaping () -> Void,
        onDismiss: @escaping () -> Void,
        onNeverTranslateLanguage: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.onTranslate = onTranslate
        self.onDismiss = onDismiss
        self.onNeverTranslateLanguage = onNeverTranslateLanguage
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "translate")
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Translate this webpage?")
                        .font(.subheadline.weight(.semibold))
                    Text("This page appears to be written in \(prompt.languageName).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel("Not Now")
            }

            HStack(spacing: 8) {
                Button(action: onTranslate) {
                    Text("Translate to English")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }

                Button("Not Now", action: onDismiss)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(8)

                Button("Never translate \(prompt.languageName)", action: onNeverTranslateLanguage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }
}

public struct BrowserTranslationToolbar: View {
    @ObservedObject var manager: BrowserTranslationManager
    let currentHost: String?
    let isIncognito: Bool
    let onShowOriginal: () -> Void
    let onTranslateAgain: () -> Void
    let onOpenSettings: () -> Void

    public init(
        manager: BrowserTranslationManager,
        currentHost: String?,
        isIncognito: Bool,
        onShowOriginal: @escaping () -> Void,
        onTranslateAgain: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.manager = manager
        self.currentHost = currentHost
        self.isIncognito = isIncognito
        self.onShowOriginal = onShowOriginal
        self.onTranslateAgain = onTranslateAgain
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "translate")
                    .foregroundColor(.accentColor)
                if manager.isTranslating {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("Translating to English...")
                        .font(.caption.weight(.semibold))
                } else if let error = manager.translationError {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .lineLimit(2)
                } else {
                    Text("Translated to English")
                        .font(.caption.weight(.semibold))
                }

                Spacer()

                if manager.isTranslated {
                    Button("Show Original", action: onShowOriginal)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.15))
                        .cornerRadius(6)
                }

                Button(action: onTranslateAgain) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Translate Again")
                .disabled(manager.isTranslating)

                Menu {
                    Button("Translation Settings", action: onOpenSettings)
                    if let host = currentHost, !host.isEmpty {
                        Button("Never Translate \(host)") {
                            manager.neverTranslateHost(host, isIncognito: isIncognito)
                            onShowOriginal()
                        }
                    }
                    if let lang = manager.detectedLanguage, !lang.isEnglish {
                        Button("Never Translate \(lang.displayName)") {
                            manager.neverTranslateLanguage(lang.languageCode, isIncognito: isIncognito)
                            onShowOriginal()
                        }
                    }
                    if manager.isTranslated {
                        Button("Show Original", action: onShowOriginal)
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.caption)
                }
                .accessibilityLabel("Translation Settings")

                Button {
                    manager.dismissToolbar()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Translation Bar")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

/// Always-mounted invisible host attached to `BrowserView` so the first-use notice sheet
/// and model-download confirmation alert appear even when `BrowserTranslationToolbar` is hidden.
public struct BrowserTranslationPromptsHost: View {
    @ObservedObject var manager: BrowserTranslationManager
    let onTranslateAgain: () -> Void

    public init(manager: BrowserTranslationManager, onTranslateAgain: @escaping () -> Void) {
        self.manager = manager
        self.onTranslateAgain = onTranslateAgain
    }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .sheet(isPresented: $manager.isShowingFirstUseNotice) {
                BergamotFirstUseNoticeSheet(
                    onContinue: {
                        manager.acceptFirstUseNotice()
                        onTranslateAgain()
                    },
                    onNotNow: {
                        manager.dismissFirstUseNotice()
                    }
                )
            }
            .alert(
                "Download Translation Model?",
                isPresented: Binding(
                    get: { manager.pendingModelDownload != nil },
                    set: { if !$0 { manager.dismissModelDownload() } }
                ),
                presenting: manager.pendingModelDownload
            ) { descriptor in
                Button("Download (\(descriptor.formattedEstimatedSize))") {
                    manager.dismissModelDownload()
                    Task { @MainActor in
                        do {
                            _ = try await manager.modelManager.downloadModel(descriptor: descriptor)
                            onTranslateAgain()
                        } catch {
                            PipelineLogger.shared.log(stage: .browser, message: "[Translation] Model download failed for \(descriptor.sourceLanguage): \(error.localizedDescription)")
                            manager.setTranslationError(error.localizedDescription)
                        }
                    }
                }
                Button("Not Now", role: .cancel) {
                    manager.dismissModelDownload()
                }
            } message: { descriptor in
                Text("To translate \(descriptor.displayName) webpages offline, download the \(descriptor.displayName) → English model (approximately \(descriptor.formattedEstimatedSize)). Webpage content stays on your device.")
            }
    }
}

public struct BergamotFirstUseNoticeSheet: View {
    let onContinue: () -> Void
    let onNotNow: () -> Void
    @Environment(\.dismiss) private var dismiss

    public init(onContinue: @escaping () -> Void, onNotNow: @escaping () -> Void) {
        self.onContinue = onContinue
        self.onNotNow = onNotNow
    }

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("SwiftDownloadEngine uses an on-device translation engine to translate webpages into English.")
                        .font(.body)

                    Text("Please be aware:")
                        .font(.subheadline.weight(.semibold))

                    VStack(alignment: .leading, spacing: 8) {
                        noticeBullet("Translation models must be downloaded before use.")
                        noticeBullet("Model downloads require an internet connection.")
                        noticeBullet("Downloaded models occupy storage space on your device.")
                        noticeBullet("Translation happens locally. Webpage content is not sent to an external translation service.")
                        noticeBullet("Translation quality may vary depending on the language and webpage.")
                        noticeBullet("Translation can temporarily increase memory usage and battery consumption.")
                        noticeBullet("Some languages and webpage content may not be supported.")
                    }

                    Text("You can manage or remove downloaded translation models in Browser Settings.")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text("By continuing, you acknowledge these limitations and agree to use the offline translation feature.")
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 4)

                    HStack(spacing: 12) {
                        Button {
                            onNotNow()
                            dismiss()
                        } label: {
                            Text("Not Now")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.secondary.opacity(0.15))
                                .foregroundColor(.primary)
                                .cornerRadius(10)
                        }

                        Button {
                            onContinue()
                            dismiss()
                        } label: {
                            Text("Continue")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.accentColor)
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                    }
                    .padding(.top, 8)
                }
                .padding(20)
            }
            .navigationTitle("Before You Translate")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func noticeBullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•")
                .font(.subheadline.weight(.bold))
                .foregroundColor(.accentColor)
            Text(text)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }
}

public struct BrowserTranslationSettingsSheet: View {
    @ObservedObject var manager: BrowserTranslationManager
    @ObservedObject private var modelManager: BergamotModelManager
    let isIncognito: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showingNoticeReview: Bool = false

    public init(manager: BrowserTranslationManager, isIncognito: Bool) {
        self.manager = manager
        self.modelManager = manager.modelManager
        self.isIncognito = isIncognito
    }

    public var body: some View {
        NavigationView {
            Form {
                Section("General") {
                    Toggle("Automatically ask to translate webpages", isOn: Binding(
                        get: { manager.preferences.automaticallyPromptToTranslate },
                        set: { newVal in
                            var copy = manager.preferences
                            copy.automaticallyPromptToTranslate = newVal
                            manager.savePreferences(copy, isIncognito: isIncognito)
                        }
                    ))
                    Toggle("Never ask to translate English webpages", isOn: Binding(
                        get: { manager.preferences.neverTranslateEnglish },
                        set: { newVal in
                            var copy = manager.preferences
                            copy.neverTranslateEnglish = newVal
                            manager.savePreferences(copy, isIncognito: isIncognito)
                        }
                    ))
                    Button("Review Offline Translation Notice") {
                        showingNoticeReview = true
                    }
                }

                Section {
                    HStack {
                        Text("Downloaded Storage")
                        Spacer()
                        Text(modelManager.formattedTotalStorage)
                            .foregroundColor(.secondary)
                    }

                    if modelManager.isRefreshingCatalog {
                        HStack {
                            ProgressView()
                            Text("Loading available models...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else if let catalogError = modelManager.catalogError {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(catalogError)
                                .font(.caption)
                                .foregroundColor(.red)
                            Button("Retry") {
                                Task { _ = try? await modelManager.refreshCatalog() }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    } else if modelManager.availableModels.isEmpty {
                        Button("Load Available Models") {
                            Task { _ = try? await modelManager.refreshCatalog() }
                        }
                        .font(.subheadline.weight(.semibold))
                    }

                    ForEach(modelManager.availableModels) { descriptor in
                        let isInstalled = modelManager.installedLanguageCodes.contains(descriptor.sourceLanguage)
                        let isDownloading = modelManager.activeDownloads.contains(descriptor.sourceLanguage)
                        let progress = modelManager.downloadProgress[descriptor.sourceLanguage] ?? 0

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(descriptor.displayName) → English")
                                    .font(.subheadline)
                                if let error = modelManager.downloadErrors[descriptor.sourceLanguage] {
                                    Text(error)
                                        .font(.caption2)
                                        .foregroundColor(.red)
                                        .lineLimit(2)
                                } else {
                                    Text(isInstalled
                                         ? "Installed • Offline ready (\(descriptor.architecture) v\(descriptor.version))"
                                         : "~\(descriptor.formattedEstimatedSize) • \(descriptor.architecture) v\(descriptor.version) • \(descriptor.license)")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            if isDownloading {
                                ProgressView(value: progress)
                                    .frame(width: 48)
                                Button("Cancel") {
                                    modelManager.cancelDownload(for: descriptor.sourceLanguage)
                                }
                                .font(.caption)
                                .foregroundColor(.red)
                            } else if isInstalled {
                                Button(role: .destructive) {
                                    manager.unloadTranslationModel()
                                    modelManager.removeModel(for: descriptor.sourceLanguage)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            } else {
                                Button("Download") {
                                    Task {
                                        _ = try? await modelManager.downloadModel(descriptor: descriptor)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("Offline Models (Bergamot)")
                } footer: {
                    Text("Models are fetched from Mozilla Remote Settings (translations-models-v2), SHA-256 verified, and stored locally. Webpage text is translated on-device.")
                }
                .task {
                    if modelManager.availableModels.isEmpty {
                        _ = try? await modelManager.refreshCatalog()
                    }
                }

                Section("Never Translate Languages") {
                    let langs = manager.preferences.excludedLanguages.sorted()
                    if langs.isEmpty {
                        Text("No excluded languages")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(langs, id: \.self) { code in
                            Text(BrowserLanguageDetector.displayName(for: code))
                        }
                        .onDelete { offsets in
                            var copy = manager.preferences
                            for idx in offsets {
                                copy.excludedLanguages.remove(langs[idx])
                            }
                            manager.savePreferences(copy, isIncognito: isIncognito)
                        }
                    }
                }

                Section("Never Translate Websites") {
                    let hosts = manager.preferences.excludedHosts.sorted()
                    if hosts.isEmpty {
                        Text("No excluded websites")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(hosts, id: \.self) { host in
                            Text(host)
                        }
                        .onDelete { offsets in
                            var copy = manager.preferences
                            for idx in offsets {
                                copy.excludedHosts.remove(hosts[idx])
                            }
                            manager.savePreferences(copy, isIncognito: isIncognito)
                        }
                    }
                }
            }
            .navigationTitle("Translation Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showingNoticeReview) {
                BergamotFirstUseNoticeSheet(
                    onContinue: {
                        modelManager.acceptFirstUseNotice()
                        showingNoticeReview = false
                    },
                    onNotNow: {
                        showingNoticeReview = false
                    }
                )
            }
        }
    }
}
#endif
