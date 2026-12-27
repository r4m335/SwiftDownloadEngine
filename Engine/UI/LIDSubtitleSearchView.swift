import Foundation

#if canImport(SwiftUI)
import SwiftUI

/// Provider-neutral sheet enabling online subtitle search and one-tap application within the player.
/// Supports anonymous search/download as well as optional Subtitle Account sign-in.
public struct LIDSubtitleSearchView: View {

    public let mediaTitle: String
    public let mediaFilename: String?
    @ObservedObject public var engine: LIDPlaybackEngine
    @StateObject private var authManager = LIDOpenSubtitlesAuthManager.shared
    @Environment(\.presentationMode) private var presentationMode

    @State private var searchText: String = ""
    @State private var selectedLanguage: String = "all"
    @State private var isSearching: Bool = false
    @State private var searchResults: [SubtitleSearchResult] = []
    @State private var downloadedSubtitles: [LIDSubtitleTrack] = []
    @State private var downloadingResultId: String? = nil
    @State private var statusMessage: String? = nil
    @State private var errorMessage: String? = nil
    @State private var showAccountSheet: Bool = false
    @State private var initialParsedMetadata: ParsedFilenameMetadata? = nil

    public init(mediaTitle: String, mediaFilename: String? = nil, engine: LIDPlaybackEngine) {
        self.mediaTitle = mediaTitle
        self.mediaFilename = mediaFilename
        self.engine = engine
    }

    public var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // Glass Search & Filter Header
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)

                            TextField(L10n.tr("Movie or Show Title"), text: $searchText)
                                .textFieldStyle(PlainTextFieldStyle())
                                .font(.subheadline)
                                #if os(iOS)
                                .autocapitalization(.none)
                                #endif
                                .disableAutocorrection(true)
                                .onSubmit {
                                    performSearch()
                                }

                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                performSearch()
                            } label: {
                                Text(L10n.tr("Search"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        (searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                                            ? Color.accentColor.opacity(0.45)
                                            : Color.accentColor,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .liquidGlassCapsule()

                        HStack {
                            Label(L10n.tr("Language"), systemImage: "globe")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(.secondary)

                            Spacer()

                            if isSearching {
                                ProgressView()
                                    .scaleEffect(0.8)
                                    .padding(.trailing, 4)
                            }

                            Picker(L10n.tr("Language"), selection: $selectedLanguage) {
                                ForEach(SubtitleLanguageCatalog.supportedLanguages, id: \.code) { item in
                                    Text(item.name).tag(item.code)
                                }
                            }
                            .pickerStyle(MenuPickerStyle())
                            .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .modifier(SubtitleSearchGlassCardModifier(cornerRadius: 16))
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                    // Content View
                    if isSearching && searchResults.isEmpty {
                        Spacer()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(L10n.tr("Searching for subtitles..."))
                                .font(.subheadline.weight(.medium))
                            Text(L10n.tr("Online subtitle search"))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .modifier(SubtitleSearchGlassCardModifier())
                        .padding(.horizontal, 24)
                        Spacer()
                    } else if searchResults.isEmpty && !isSearching {
                        Spacer()
                        VStack(spacing: 12) {
                            Image(systemName: "captions.bubble")
                                .scaledFont(size: 40)
                                .foregroundColor(.secondary)
                            Text(L10n.tr("No subtitles found"))
                                .font(.headline)
                            Text(L10n.tr("Try refining your search keywords or switching languages."))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity)
                        .modifier(SubtitleSearchGlassCardModifier())
                        .padding(.horizontal, 24)
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(L10n.tr("ONLINE RESULTS (%@)", String(describing: searchResults.count)))
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 4)

                                    VStack(spacing: 0) {
                                        ForEach(Array(searchResults.enumerated()), id: \.element.id) { index, result in
                                            SubtitleResultRow(
                                                result: result,
                                                isDownloading: downloadingResultId == result.id,
                                                onSelect: {
                                                    downloadAndApply(result: result)
                                                }
                                            )
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)

                                            if index < searchResults.count - 1 {
                                                Divider().opacity(0.5).padding(.leading, 58)
                                            }
                                        }
                                    }
                                    .modifier(SubtitleSearchGlassCardModifier())
                                }

                                if !downloadedSubtitles.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(L10n.tr("DOWNLOADED SUBTITLES"))
                                            .font(.caption2.weight(.bold))
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 4)

                                        VStack(spacing: 0) {
                                            ForEach(Array(downloadedSubtitles.enumerated()), id: \.element.id) { index, track in
                                                HStack(spacing: 10) {
                                                    VStack(alignment: .leading, spacing: 3) {
                                                        Text(track.displayName)
                                                            .font(.subheadline.weight(.medium))
                                                            .lineLimit(1)
                                                        if let extURL = track.externalURL {
                                                            Text(extURL.lastPathComponent)
                                                                .font(.caption2)
                                                                .foregroundColor(.secondary)
                                                                .lineLimit(1)
                                                        }
                                                    }

                                                    Spacer()

                                                    if engine.trackManager.selectedSubtitleTrack.id == track.id {
                                                        Image(systemName: "checkmark.circle.fill")
                                                            .foregroundColor(.green)
                                                    } else {
                                                        Button {
                                                            engine.selectSubtitleTrack(track)
                                                        } label: {
                                                            Text(L10n.tr("Apply"))
                                                                .font(.caption.weight(.semibold))
                                                                .foregroundColor(.accentColor)
                                                                .padding(.horizontal, 10)
                                                                .padding(.vertical, 5)
                                                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                                        }
                                                        .buttonStyle(.plain)
                                                    }

                                                    if let extURL = track.externalURL {
                                                        Button(role: .destructive) {
                                                            deleteSubtitle(url: extURL)
                                                        } label: {
                                                            Image(systemName: "trash")
                                                                .font(.caption.weight(.semibold))
                                                                .foregroundColor(.red)
                                                                .frame(width: 30, height: 30)
                                                                .background(Color.red.opacity(0.10), in: Circle())
                                                        }
                                                        .buttonStyle(.plain)
                                                    }
                                                }
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 10)

                                                if index < downloadedSubtitles.count - 1 {
                                                    Divider().opacity(0.5).padding(.leading, 14)
                                                }
                                            }
                                        }
                                        .modifier(SubtitleSearchGlassCardModifier())
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 56)
                        }
                    }
                }

                if let status = statusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(status)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlassCapsule()
                    .padding(.bottom, 16)
                } else if let err = errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(err)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.red)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlassCapsule()
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle(L10n.tr("Online Subtitle Search"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Close")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAccountSheet = true
                    } label: {
                        Image(systemName: authManager.isSignedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                    }
                    .accessibilityLabel(L10n.tr("Subtitle Account"))
                }
            }
            .sheet(isPresented: $showAccountSheet) {
                SubtitleAccountSheet(authManager: authManager)
            }
            .task {
                setupInitialQueryAndSearch()
                await refreshDownloadedSubtitles()
            }
        }
    }

    // MARK: - Actions

    private func setupInitialQueryAndSearch() {
        let preferredSource: String
        if let filename = mediaFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !filename.isEmpty {
            let parsedFile = LIDFilenameMetadataParser.parse(filename)
            let parsedTitle = LIDFilenameMetadataParser.parse(mediaTitle)
            // Prefer whichever string actually contains episode/year/release metadata.
            if parsedFile.season != nil || parsedFile.year != nil || parsedFile.releaseGroup != nil {
                preferredSource = filename
                self.initialParsedMetadata = parsedFile
            } else {
                preferredSource = mediaTitle.isEmpty ? filename : mediaTitle
                self.initialParsedMetadata = parsedTitle
            }
        } else {
            preferredSource = mediaTitle
            self.initialParsedMetadata = LIDFilenameMetadataParser.parse(mediaTitle)
        }

        let parsed = self.initialParsedMetadata ?? LIDFilenameMetadataParser.parse(preferredSource)
        self.searchText = parsed.fullSearchString
        performSearch()
    }

    private func performSearch() {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        errorMessage = nil
        statusMessage = nil

        let parsed = LIDFilenameMetadataParser.parse(trimmed)
        let baseline = initialParsedMetadata
        let query = SubtitleSearchQuery(
            query: parsed.title,
            rawFilename: mediaFilename ?? baseline?.rawFilename,
            season: parsed.season ?? baseline?.season,
            episode: parsed.episode ?? baseline?.episode,
            year: parsed.year ?? baseline?.year,
            releaseGroup: parsed.releaseGroup ?? baseline?.releaseGroup,
            resolution: parsed.resolution ?? baseline?.resolution,
            sourceRip: parsed.sourceRip ?? baseline?.sourceRip,
            language: selectedLanguage
        )

        Task {
            let outcome = await engine.searchSubtitlesWithDiagnostics(query: query)
            await MainActor.run {
                self.searchResults = outcome.results
                self.isSearching = false
                if let diagnosticError = outcome.userFriendlyErrorMessage {
                    self.errorMessage = diagnosticError
                } else if outcome.results.isEmpty {
                    self.errorMessage = "No matching subtitles found for this title."
                }
            }
        }
    }

    private func downloadAndApply(result: SubtitleSearchResult) {
        downloadingResultId = result.id
        errorMessage = nil

        Task {
            do {
                let track = try await engine.downloadAndApplySubtitle(result: result, forMediaTitle: mediaTitle)
                await MainActor.run {
                    self.downloadingResultId = nil
                    self.statusMessage = "Applied: \(track.displayName)"
                }
                await refreshDownloadedSubtitles()
            } catch {
                await MainActor.run {
                    self.downloadingResultId = nil
                    self.errorMessage = "Failed to download subtitle: \(error.localizedDescription)"
                }
            }
        }
    }

    private func refreshDownloadedSubtitles() async {
        let subs = await engine.listDownloadedSubtitles(for: mediaTitle)
        await MainActor.run {
            self.downloadedSubtitles = subs
        }
    }

    private func deleteSubtitle(url: URL) {
        Task {
            do {
                try await engine.deleteDownloadedSubtitle(url: url)
            } catch {
                PipelineLogger.shared.log(stage: .ui, message: "Failed to delete subtitle \(url.path): \(error)")
            }
            await refreshDownloadedSubtitles()
        }
    }

    private var fieldBackground: Color {
        #if os(iOS)
        return Color(.secondarySystemBackground)
        #else
        return Color.secondary.opacity(0.15)
        #endif
    }

    private var headerBackground: Color {
        #if os(iOS)
        return Color(.systemBackground)
        #else
        return Color.secondary.opacity(0.08)
        #endif
    }
}

/// Optional account sheet for higher subtitle download quotas. Anonymous search always works without signing in.
private struct SubtitleAccountSheet: View {
    @ObservedObject var authManager: LIDOpenSubtitlesAuthManager
    @Environment(\.presentationMode) private var presentationMode
    @State private var username: String = ""
    @State private var password: String = ""

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        if authManager.isSignedIn {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L10n.tr("SUBTITLE ACCOUNT"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.secondary)
                                HStack {
                                    Text(L10n.tr("Signed in"))
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text(authManager.accountUsername ?? "Account")
                                        .font(.subheadline.weight(.semibold))
                                }
                                Button(role: .destructive) {
                                    Task {
                                        await authManager.signOut()
                                    }
                                } label: {
                                    Text(L10n.tr("Sign Out"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.red)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(Color.red.opacity(0.10), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(16)
                            .modifier(SubtitleSearchGlassCardModifier())
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(L10n.tr("SUBTITLE ACCOUNT"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.secondary)
                                TextField(L10n.tr("Username"), text: $username)
                                    .font(.subheadline)
                                    #if os(iOS)
                                    .autocapitalization(.none)
                                    #endif
                                    .disableAutocorrection(true)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                SecureField(L10n.tr("Password"), text: $password)
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                Button {
                                    Task {
                                        try? await authManager.signIn(username: username, password: password)
                                        if authManager.isSignedIn {
                                            password = ""
                                            presentationMode.wrappedValue.dismiss()
                                        }
                                    }
                                } label: {
                                    Group {
                                        if authManager.isBusy {
                                            ProgressView().tint(.white)
                                        } else {
                                            Text(L10n.tr("Sign In"))
                                                .font(.subheadline.weight(.semibold))
                                        }
                                    }
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(
                                        (authManager.isBusy || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                                            ? Color.accentColor.opacity(0.45)
                                            : Color.accentColor,
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(authManager.isBusy || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)

                                Text(L10n.tr("Signing in is optional. You can search and download subtitles anonymously."))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(16)
                            .modifier(SubtitleSearchGlassCardModifier())
                        }

                        if let err = authManager.lastErrorMessage, !err.isEmpty {
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.tr("Subtitle Account"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Close")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
    }
}

/// A single provider-neutral row representing an online subtitle search result.
private struct SubtitleResultRow: View {
    let result: SubtitleSearchResult
    let isDownloading: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(result.languageCode.uppercased())
                .scaledFont(size: 11, weight: .bold)
                .foregroundColor(.white)
                .frame(width: 32, height: 24)
                .background(badgeColor(for: result.matchQuality))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 3) {
                Text(result.releaseName ?? result.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    Text(L10n.tr("Subtitle source"))
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Text("•")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Text(result.format.uppercased())
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    if result.isHearingImpaired {
                        Text(L10n.tr("• HI"))
                            .font(.caption2)
                            .foregroundColor(.blue)
                    }

                    Spacer()

                    Text(result.matchQuality.rawValue)
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(badgeColor(for: result.matchQuality))
                }
            }

            if isDownloading {
                ProgressView()
                    .scaleEffect(0.8)
            } else {
                Button {
                    onSelect()
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundColor(.accentColor)
                }
                .accessibilityLabel(L10n.tr("Download Subtitle"))
                .buttonStyle(BorderlessButtonStyle())
            }
        }
        .padding(.vertical, 4)
    }

    private func badgeColor(for quality: SubtitleMatchQuality) -> Color {
        switch quality {
        case .exactHash, .exactRelease:
            return .green
        case .exactEpisode:
            return .blue
        case .titleAndYear:
            return .orange
        case .keywordMatch:
            return .secondary
        }
    }
}

private struct SubtitleSearchGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 20

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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
