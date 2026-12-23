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
            VStack(spacing: 0) {
                // Search & Filter Header
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)

                        TextField(L10n.tr("Movie or Show Title"), text: $searchText)
                            .textFieldStyle(PlainTextFieldStyle())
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
                        }

                        Button(L10n.tr("Search")) {
                            performSearch()
                        }
                        .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                    }
                    .padding(10)
                    .background(fieldBackground)
                    .cornerRadius(10)

                    HStack {
                        Text(L10n.tr("Language:"))
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Picker(L10n.tr("Language"), selection: $selectedLanguage) {
                            ForEach(SubtitleLanguageCatalog.supportedLanguages, id: \.code) { item in
                                Text(item.name).tag(item.code)
                            }
                        }
                        .pickerStyle(MenuPickerStyle())

                        Spacer()

                        if isSearching {
                            ProgressView()
                                .scaleEffect(0.8)
                        }
                    }
                }
                .padding()
                .background(headerBackground)

                Divider()

                // Content View
                if isSearching && searchResults.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        ProgressView(L10n.tr("Searching for subtitles..."))
                            .font(.subheadline)
                        Text(L10n.tr("Online subtitle search"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                } else if searchResults.isEmpty && !isSearching {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "captions.bubble")
                            .scaledFont(size: 48)
                            .foregroundColor(.secondary)
                        Text(L10n.tr("No subtitles found"))
                            .font(.headline)
                        Text(L10n.tr("Try refining your search keywords or switching languages."))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                } else {
                    List {
                        Section(header: Text(L10n.tr("Online Results (%@)", String(describing: searchResults.count)))) {
                            ForEach(searchResults) { result in
                                SubtitleResultRow(
                                    result: result,
                                    isDownloading: downloadingResultId == result.id,
                                    onSelect: {
                                        downloadAndApply(result: result)
                                    }
                                )
                            }
                        }

                        if !downloadedSubtitles.isEmpty {
                            Section(header: Text(L10n.tr("Downloaded Subtitles"))) {
                                ForEach(downloadedSubtitles) { track in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(track.displayName)
                                                .font(.subheadline)
                                                .lineLimit(1)
                                            if let extURL = track.externalURL {
                                                Text(extURL.lastPathComponent)
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }

                                        Spacer()

                                        if engine.trackManager.selectedSubtitleTrack.id == track.id {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundColor(.green)
                                        } else {
                                            Button(L10n.tr("Apply")) {
                                                engine.selectSubtitleTrack(track)
                                            }
                                            .font(.caption)
                                            .buttonStyle(.bordered)
                                        }

                                        if let extURL = track.externalURL {
                                            Button(role: .destructive) {
                                                deleteSubtitle(url: extURL)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .foregroundColor(.red)
                                            }
                                            .buttonStyle(.borderless)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    #if os(iOS)
                    .listStyle(InsetGroupedListStyle())
                    #else
                    .listStyle(.automatic)
                    #endif
                }

                if let status = statusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundColor(.green)
                        .padding(8)
                }

                if let err = errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(8)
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
            Form {
                if authManager.isSignedIn {
                    Section(header: Text(L10n.tr("Subtitle Account"))) {
                        HStack {
                            Text(L10n.tr("Signed in"))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(authManager.accountUsername ?? "Account")
                                .fontWeight(.medium)
                        }
                        Button(role: .destructive) {
                            Task {
                                await authManager.signOut()
                            }
                        } label: {
                            Text(L10n.tr("Sign Out"))
                        }
                    }
                } else {
                    Section(
                        header: Text(L10n.tr("Subtitle Account")),
                        footer: Text(L10n.tr("Signing in is optional. You can search and download subtitles anonymously."))
                    ) {
                        TextField(L10n.tr("Username"), text: $username)
                            #if os(iOS)
                            .autocapitalization(.none)
                            #endif
                            .disableAutocorrection(true)
                        SecureField(L10n.tr("Password"), text: $password)
                        Button {
                            Task {
                                try? await authManager.signIn(username: username, password: password)
                                if authManager.isSignedIn {
                                    password = ""
                                    presentationMode.wrappedValue.dismiss()
                                }
                            }
                        } label: {
                            if authManager.isBusy {
                                ProgressView()
                            } else {
                                Text(L10n.tr("Sign In"))
                                    .fontWeight(.semibold)
                            }
                        }
                        .disabled(authManager.isBusy || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    }
                }

                if let err = authManager.lastErrorMessage, !err.isEmpty {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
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
#endif
