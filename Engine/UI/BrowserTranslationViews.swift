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
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}

public struct BrowserTranslationSettingsSheet: View {
    @ObservedObject var manager: BrowserTranslationManager
    let isIncognito: Bool
    @Environment(\.dismiss) private var dismiss

    public init(manager: BrowserTranslationManager, isIncognito: Bool) {
        self.manager = manager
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
        }
    }
}
#endif
