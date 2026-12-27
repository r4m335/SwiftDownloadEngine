#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

public struct BrowserBookmarksAndHistoryView: View {
    @ObservedObject public var viewModel: BrowserViewModel
    @Environment(\.dismiss) private var dismiss

    private var bookmarkStore: BrowserBookmarkStore {
        viewModel.bookmarkStore
    }

    private var historyStore: BrowserHistoryStore {
        viewModel.historyStore
    }

    public enum DisplayMode: String, CaseIterable, Identifiable {
        case bookmarks = "Bookmarks"
        case history = "History"
        public var id: String { rawValue }
    }

    @State private var selectedMode: DisplayMode = .bookmarks
    @State private var searchQuery: String = ""
    @State private var currentFolderID: UUID? = nil
    @State private var folderPath: [BrowserBookmarkFolder] = []
    @State private var bookmarkSort: BrowserBookmarkSort = .dateAddedDesc
    @State private var changeToken: UUID = UUID()

    // Folder creation & rename
    @State private var isShowingNewFolderDialog: Bool = false
    @State private var newFolderTitle: String = ""
    @State private var isShowingRenameFolderDialog: Bool = false
    @State private var folderToRename: BrowserBookmarkFolder? = nil
    @State private var renameFolderTitle: String = ""

    // Folder move
    @State private var isShowingMoveFolderSheet: Bool = false
    @State private var folderToMove: BrowserBookmarkFolder? = nil
    @State private var moveTargetParentID: UUID? = nil

    // Folder delete alert
    @State private var isShowingDeleteFolderAlert: Bool = false
    @State private var folderToDelete: BrowserBookmarkFolder? = nil

    // Bookmark edit
    @State private var isShowingEditBookmarkSheet: Bool = false
    @State private var bookmarkToEdit: BrowserBookmarkItem? = nil
    @State private var editBookmarkTitle: String = ""
    @State private var editBookmarkURLString: String = ""
    @State private var editBookmarkFolderID: UUID? = nil

    // Duplicate bookmark prompt
    @State private var isShowingDuplicateAlert: Bool = false
    @State private var pendingBookmark: (title: String, url: URL, folderID: UUID?)? = nil
    @State private var duplicateExistingTitle: String = ""

    // History clear
    @State private var isShowingClearHistoryDialog: Bool = false

    // Share Sheet
    @State private var isShowingShareSheet: Bool = false
    @State private var shareItems: [Any] = []

    // Import / Export
    @State private var isShowingImportSheet: Bool = false
    @State private var importHTMLText: String = ""
    @State private var isShowingImportSummaryAlert: Bool = false
    @State private var importSummary: BookmarkImportSummary = BookmarkImportSummary()

    public init(viewModel: BrowserViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = changeToken
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    Picker(L10n.tr("View"), selection: $selectedMode) {
                        ForEach(DisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    if selectedMode == .bookmarks {
                        bookmarksView
                    } else {
                        historyView
                    }
                }
            }
            .navigationTitle(navigationTitle)
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $searchQuery, prompt: selectedMode == .bookmarks ? "Search bookmarks" : "Search history")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Done")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    trailingToolbarItem
                }
            }
            // Listen for reactive store changes
            .onReceive(NotificationCenter.default.publisher(for: BrowserBookmarkStore.didChangeNotification)) { _ in
                changeToken = UUID()
            }
            .onReceive(NotificationCenter.default.publisher(for: BrowserHistoryStore.didChangeNotification)) { _ in
                changeToken = UUID()
            }
            // New Folder dialog
            .alert(L10n.tr("New Folder"), isPresented: $isShowingNewFolderDialog) {
                TextField(L10n.tr("Folder name"), text: $newFolderTitle)
                Button(L10n.tr("Cancel"), role: .cancel) { }
                Button(L10n.tr("Create")) {
                    let title = newFolderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return }
                    bookmarkStore.createFolder(title: title, parentFolderID: currentFolderID)
                }
            } message: {
                Text(L10n.tr("Enter a name for the new bookmark folder."))
            }
            // Rename Folder dialog
            .alert(L10n.tr("Rename Folder"), isPresented: $isShowingRenameFolderDialog) {
                TextField(L10n.tr("Folder name"), text: $renameFolderTitle)
                Button(L10n.tr("Cancel"), role: .cancel) { }
                Button(L10n.tr("Save")) {
                    guard let folder = folderToRename else { return }
                    let title = renameFolderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !title.isEmpty else { return }
                    bookmarkStore.renameFolder(id: folder.id, newTitle: title)
                    if let index = folderPath.firstIndex(where: { $0.id == folder.id }) {
                        folderPath[index].title = title
                    }
                }
            } message: {
                Text(L10n.tr("Enter a new name for '%@'.", String(describing: folderToRename?.title ?? "Folder")))
            }
            // Delete Folder confirmation
            .alert(L10n.tr("Delete Folder?"), isPresented: $isShowingDeleteFolderAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) { folderToDelete = nil }
                Button(L10n.tr("Delete"), role: .destructive) {
                    if let f = folderToDelete {
                        bookmarkStore.deleteFolder(id: f.id)
                        folderToDelete = nil
                    }
                }
            } message: {
                Text(L10n.tr("Deleting '%@' will permanently remove all of its subfolders and bookmarks.", String(describing: folderToDelete?.title ?? "this folder")))
            }
            // Duplicate Bookmark Alert
            .alert(L10n.tr("Bookmark Already Exists"), isPresented: $isShowingDuplicateAlert) {
                Button(L10n.tr("Cancel"), role: .cancel) { pendingBookmark = nil }
                Button(L10n.tr("Add Anyway")) {
                    if let p = pendingBookmark {
                        bookmarkStore.addBookmark(
                            title: p.title,
                            url: p.url,
                            folderID: p.folderID
                        )
                    }
                    pendingBookmark = nil
                }
            } message: {
                Text(L10n.tr("A bookmark for this URL already exists ('%@'). Would you like to add it anyway?", String(describing: duplicateExistingTitle)))
            }
            // Clear History Dialog
            .confirmationDialog("Clear Browsing History", isPresented: $isShowingClearHistoryDialog, titleVisibility: .visible) {
                Button(L10n.tr("Last Hour"), role: .destructive) {
                    let cutoff = Calendar.current.date(byAdding: .hour, value: -1, to: Date())
                    historyStore.clearHistory(since: cutoff)
                }
                Button(L10n.tr("Today"), role: .destructive) {
                    let cutoff = Calendar.current.startOfDay(for: Date())
                    historyStore.clearHistory(since: cutoff)
                }
                Button(L10n.tr("All Time"), role: .destructive) {
                    historyStore.clearAllHistory()
                }
                Button(L10n.tr("Cancel"), role: .cancel) { }
            } message: {
                Text(L10n.tr("Select the time range of browsing history to remove."))
            }
            // Import Summary Alert
            .alert(L10n.tr("Bookmarks Imported"), isPresented: $isShowingImportSummaryAlert) {
                Button(L10n.tr("OK"), role: .cancel) { }
            } message: {
                Text(L10n.tr("Found: %@\nImported: %@ bookmarks, %@ folders\nSkipped: %@ (%@ duplicates)", String(describing: importSummary.totalFound), String(describing: importSummary.importedBookmarksCount), String(describing: importSummary.importedFoldersCount), String(describing: importSummary.skippedCount), String(describing: importSummary.duplicateCount)))
            }
            // Edit Bookmark Sheet
            .sheet(isPresented: $isShowingEditBookmarkSheet) {
                editBookmarkSheetView
            }
            // Move Folder Sheet
            .sheet(isPresented: $isShowingMoveFolderSheet) {
                moveFolderSheetView
            }
            // Import Bookmarks Sheet
            .sheet(isPresented: $isShowingImportSheet) {
                importBookmarksSheetView
            }
            // Share Sheet
            .sheet(isPresented: $isShowingShareSheet) {
                BrowserShareSheet(items: shareItems)
            }
        }
    }

    private var navigationTitle: String {
        if selectedMode == .history {
            return "History"
        }
        if let last = folderPath.last {
            return last.title
        }
        return "Bookmarks"
    }

    @ViewBuilder
    private var trailingToolbarItem: some View {
        if selectedMode == .bookmarks {
            Menu {
                Button {
                    addCurrentPageBookmark()
                } label: {
                    Label(L10n.tr("Bookmark Current Page"), systemImage: "star")
                }
                .disabled(viewModel.currentURL == nil)

                Button {
                    newFolderTitle = ""
                    isShowingNewFolderDialog = true
                } label: {
                    Label(L10n.tr("New Folder"), systemImage: "folder.badge.plus")
                }

                Menu("Sort By") {
                    ForEach(BrowserBookmarkSort.allCases) { sort in
                        Button {
                            bookmarkSort = sort
                        } label: {
                            HStack {
                                Text(sort.rawValue)
                                if bookmarkSort == sort {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Divider()

                Button {
                    exportBookmarks()
                } label: {
                    Label(L10n.tr("Export Bookmarks (HTML)..."), systemImage: "square.and.arrow.up")
                }

                Button {
                    importHTMLText = ""
                    isShowingImportSheet = true
                } label: {
                    Label(L10n.tr("Import Bookmarks (HTML)..."), systemImage: "square.and.arrow.down")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        } else {
            Button {
                isShowingClearHistoryDialog = true
            } label: {
                Text(L10n.tr("Clear"))
                    .foregroundColor(.red)
            }
            .disabled(historyStore.allEntries.isEmpty)
        }
    }

    private var searchField: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField(selectedMode == .bookmarks ? "Search bookmarks" : "Search history", text: $searchQuery)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(8)
        #if canImport(UIKit)
        .background(Color(UIColor.secondarySystemBackground))
        #else
        .background(Color.secondary.opacity(0.15))
        #endif
        .cornerRadius(10)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    // MARK: - Bookmarks View

    @ViewBuilder
    private var bookmarksView: some View {
        let store = bookmarkStore
        if !searchQuery.isEmpty {
            let results = store.search(query: searchQuery)
            if results.isEmpty {
                emptyState(icon: "star.slash", title: "No Bookmarks Found", message: "No bookmarks matched '\(searchQuery)'.")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            bookmarkRow(item)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            if index < results.count - 1 {
                                Divider().opacity(0.5).padding(.leading, 50)
                            }
                        }
                    }
                    .modifier(BookmarksGlassCardModifier())
                    .padding(16)
                }
            }
        } else {
            let subfolders = store.subfolders(in: currentFolderID)
            let items = store.sortedBookmarks(in: currentFolderID, by: bookmarkSort)

            if subfolders.isEmpty && items.isEmpty {
                emptyState(
                    icon: "star",
                    title: "No Bookmarks",
                    message: "Tap the options menu at the top to bookmark the active page, create a folder, or import bookmarks."
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !folderPath.isEmpty {
                            Button {
                                _ = folderPath.popLast()
                                currentFolderID = folderPath.last?.id
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "chevron.backward")
                                        .font(.caption.bold())
                                    Text(L10n.tr("Back to %@", String(describing: folderPath.dropLast().last?.title ?? "Bookmarks")))
                                        .font(.subheadline.weight(.medium))
                                }
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule()
                            }
                            .buttonStyle(.plain)
                        }

                        if !subfolders.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.tr("FOLDERS"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 4)

                                VStack(spacing: 0) {
                                    ForEach(Array(subfolders.enumerated()), id: \.element.id) { index, folder in
                                        folderRow(folder)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 11)
                                        if index < subfolders.count - 1 {
                                            Divider().opacity(0.5).padding(.leading, 46)
                                        }
                                    }
                                }
                                .modifier(BookmarksGlassCardModifier())
                            }
                        }

                        if !items.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.tr("BOOKMARKS"))
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 4)

                                VStack(spacing: 0) {
                                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                        bookmarkRow(item)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                        if index < items.count - 1 {
                                            Divider().opacity(0.5).padding(.leading, 50)
                                        }
                                    }
                                }
                                .modifier(BookmarksGlassCardModifier())
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    @ViewBuilder
    private func folderRow(_ folder: BrowserBookmarkFolder) -> some View {
        let store = bookmarkStore
        Button {
            folderPath.append(folder)
            currentFolderID = folder.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder.fill")
                    .foregroundColor(.yellow)
                Text(folder.title)
                    .foregroundColor(.primary)
                Spacer()
                Text("\(store.bookmarks(in: folder.id).count)")
                    .font(.caption2.monospacedDigit().bold())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14))
                    .foregroundColor(.secondary)
                    .clipShape(Capsule())
                Image(systemName: "chevron.forward")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .contextMenu {
            Button {
                folderToRename = folder
                renameFolderTitle = folder.title
                isShowingRenameFolderDialog = true
            } label: {
                Label(L10n.tr("Rename"), systemImage: "pencil")
            }

            Button {
                folderToMove = folder
                moveTargetParentID = folder.parentFolderID
                isShowingMoveFolderSheet = true
            } label: {
                Label(L10n.tr("Move Folder..."), systemImage: "folder.badge.gearshape")
            }

            Divider()

            Button(role: .destructive) {
                folderToDelete = folder
                isShowingDeleteFolderAlert = true
            } label: {
                Label(L10n.tr("Delete"), systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func bookmarkRow(_ item: BrowserBookmarkItem) -> some View {
        let store = bookmarkStore
        Button {
            viewModel.load(url: item.url)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "globe")
                    .foregroundColor(.blue)
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(item.url.host ?? item.url.absoluteString)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                viewModel.load(url: item.url)
                dismiss()
            } label: {
                Label(L10n.tr("Open"), systemImage: "arrow.up.right")
            }

            Button {
                _ = viewModel.createNewTab(with: item.url)
                dismiss()
            } label: {
                Label(L10n.tr("Open in New Tab"), systemImage: "plus.rectangle.on.rectangle")
            }

            Button {
                bookmarkToEdit = item
                editBookmarkTitle = item.title
                editBookmarkURLString = item.url.absoluteString
                editBookmarkFolderID = item.folderID
                isShowingEditBookmarkSheet = true
            } label: {
                Label(L10n.tr("Edit Bookmark"), systemImage: "pencil")
            }

            Button {
                #if canImport(UIKit)
                UIPasteboard.general.string = item.url.absoluteString
                #endif
            } label: {
                Label(L10n.tr("Copy URL"), systemImage: "doc.on.doc")
            }

            Button {
                shareItems = [item.url]
                isShowingShareSheet = true
            } label: {
                Label(L10n.tr("Share Link"), systemImage: "square.and.arrow.up")
            }

            Divider()

            Button(role: .destructive) {
                store.deleteBookmark(id: item.id)
            } label: {
                Label(L10n.tr("Delete"), systemImage: "trash")
            }
        }
    }

    private func addCurrentPageBookmark() {
        guard let url = viewModel.currentURL else { return }
        let title = viewModel.pageTitle.isEmpty ? (url.host ?? "Bookmark") : viewModel.pageTitle
        let store = bookmarkStore
        if let existing = store.findDuplicate(for: url) {
            duplicateExistingTitle = existing.title
            pendingBookmark = (title: title, url: url, folderID: currentFolderID)
            isShowingDuplicateAlert = true
        } else {
            store.addBookmark(
                title: title,
                url: url,
                folderID: currentFolderID
            )
        }
    }

    private func exportBookmarks() {
        let store = bookmarkStore
        let html = BrowserBookmarkExporter.exportToHTML(store: store)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarks.html")
        do {
            try html.write(to: tempURL, atomically: true, encoding: .utf8)
            shareItems = [tempURL]
            isShowingShareSheet = true
        } catch {
            PipelineLogger.shared.log(stage: .browser, message: "Failed to export bookmarks to HTML: \(error)")
        }
    }

    // MARK: - History View

    @ViewBuilder
    private var historyView: some View {
        let store = historyStore
        if !searchQuery.isEmpty {
            let results = store.searchHistory(query: searchQuery)
            if results.isEmpty {
                emptyState(icon: "clock.badge.xmark", title: "No History Found", message: "No entries matched '\(searchQuery)'.")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                            historyRow(entry)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            if index < results.count - 1 {
                                Divider().opacity(0.5).padding(.leading, 46)
                            }
                        }
                    }
                    .modifier(BookmarksGlassCardModifier())
                    .padding(16)
                }
            }
        } else {
            let groups = store.groupedChronologically()
            if groups.isEmpty {
                emptyState(icon: "clock", title: "No Browsing History", message: "Webpages you visit in standard tabs will appear here.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(group.sectionTitle.uppercased())
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 4)

                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                        historyRow(entry)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                        if index < group.entries.count - 1 {
                                            Divider().opacity(0.5).padding(.leading, 46)
                                        }
                                    }
                                }
                                .modifier(BookmarksGlassCardModifier())
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    @ViewBuilder
    private func historyRow(_ entry: BrowserHistoryEntry) -> some View {
        let store = historyStore
        Button {
            viewModel.load(url: entry.url)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock")
                    .foregroundColor(.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title)
                        .font(.body)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(entry.url.absoluteString)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if entry.visitCount > 1 {
                    Text("×\(entry.visitCount)")
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        #if canImport(UIKit)
                        .background(Color(UIColor.tertiarySystemFill))
                        #else
                        .background(Color.secondary.opacity(0.12))
                        #endif
                        .clipShape(Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                viewModel.load(url: entry.url)
                dismiss()
            } label: {
                Label(L10n.tr("Open"), systemImage: "arrow.up.right")
            }

            Button {
                _ = viewModel.createNewTab(with: entry.url)
                dismiss()
            } label: {
                Label(L10n.tr("Open in New Tab"), systemImage: "plus.rectangle.on.rectangle")
            }

            Button {
                #if canImport(UIKit)
                UIPasteboard.general.string = entry.url.absoluteString
                #endif
            } label: {
                Label(L10n.tr("Copy URL"), systemImage: "doc.on.doc")
            }

            Button {
                shareItems = [entry.url]
                isShowingShareSheet = true
            } label: {
                Label(L10n.tr("Share Link"), systemImage: "square.and.arrow.up")
            }

            Divider()

            Button(role: .destructive) {
                store.deleteEntry(id: entry.id)
            } label: {
                Label(L10n.tr("Delete"), systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.blue.opacity(0.16), Color.indigo.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 74, height: 74)
                    Image(systemName: icon)
                        .scaledFont(size: 32, weight: .semibold)
                        .foregroundColor(.blue)
                }
                Text(title)
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(BookmarksGlassCardModifier())
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Subviews & Sheets

    @ViewBuilder
    private var editBookmarkSheetView: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(L10n.tr("BOOKMARK DETAILS"))
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)
                            TextField(L10n.tr("Title"), text: $editBookmarkTitle)
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            TextField("URL", text: $editBookmarkURLString)
                                .font(.subheadline)
                                #if canImport(UIKit)
                                .autocapitalization(.none)
                                .keyboardType(.URL)
                                #endif
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .padding(16)
                        .modifier(BookmarksGlassCardModifier())

                        VStack(alignment: .leading, spacing: 10) {
                            Text(L10n.tr("FOLDER"))
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)
                            HStack {
                                Text(L10n.tr("Location"))
                                    .font(.subheadline)
                                Spacer()
                                Picker(L10n.tr("Folder"), selection: $editBookmarkFolderID) {
                                    Text(L10n.tr("Root / Bookmarks")).tag(UUID?.none)
                                    ForEach(bookmarkStore.allFolders) { folder in
                                        Text(folder.title).tag(UUID?.some(folder.id))
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }
                        .padding(16)
                        .modifier(BookmarksGlassCardModifier())
                    }
                    .padding(16)
                }
            }
            .navigationTitle(L10n.tr("Edit Bookmark"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        isShowingEditBookmarkSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Save")) {
                        guard let item = bookmarkToEdit,
                              let url = URL(string: editBookmarkURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
                              !editBookmarkTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            return
                        }
                        bookmarkStore.updateBookmark(
                            id: item.id,
                            title: editBookmarkTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                            url: url,
                            folderID: editBookmarkFolderID
                        )
                        isShowingEditBookmarkSheet = false
                    }
                    .disabled(
                        editBookmarkTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        URL(string: editBookmarkURLString.trimmingCharacters(in: .whitespacesAndNewlines)) == nil
                    )
                }
            }
        }
        .modernStackNavigation()
    }

    @ViewBuilder
    private var moveFolderSheetView: some View {
        let store = bookmarkStore
        let candidateFolders = store.allFolders.filter { f in
            guard let moving = folderToMove else { return true }
            return f.id != moving.id && store.canMoveFolder(id: moving.id, toParentID: f.id)
        }

        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("TARGET LOCATION"))
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.secondary)
                        HStack {
                            Text(L10n.tr("Move To"))
                                .font(.subheadline)
                            Spacer()
                            Picker(L10n.tr("Move To"), selection: $moveTargetParentID) {
                                Text(L10n.tr("Top Level / Root")).tag(UUID?.none)
                                ForEach(candidateFolders) { folder in
                                    Text(folder.title).tag(UUID?.some(folder.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                    }
                    .padding(16)
                    .modifier(BookmarksGlassCardModifier())
                    .padding(16)
                }
            }
            .navigationTitle(L10n.tr("Move Folder"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        isShowingMoveFolderSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Move")) {
                        if let moving = folderToMove {
                            tryLogged({ try store.moveFolder(id: moving.id, toParentID: moveTargetParentID) })
                        }
                        isShowingMoveFolderSheet = false
                    }
                }
            }
        }
        .modernStackNavigation()
    }

    @ViewBuilder
    private var importBookmarksSheetView: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Paste Netscape Bookmark HTML below or tap 'Paste from Clipboard'."))
                            .font(.footnote)
                            .foregroundColor(.secondary)

                        #if canImport(UIKit)
                        Button {
                            if let string = UIPasteboard.general.string {
                                importHTMLText = string
                            }
                        } label: {
                            Label(L10n.tr("Paste from Clipboard"), systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        #endif

                        TextEditor(text: $importHTMLText)
                            .frame(minHeight: 220)
                            .padding(6)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(16)
                    .modifier(BookmarksGlassCardModifier())

                    Spacer()
                }
                .padding(16)
            }
            .navigationTitle(L10n.tr("Import Bookmarks"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) {
                        isShowingImportSheet = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("Import")) {
                        let store = bookmarkStore
                        let summary = BrowserBookmarkImporter.importHTMLString(
                            importHTMLText,
                            intoFolderID: currentFolderID,
                            store: store,
                            skipDuplicates: true
                        )
                        importSummary = summary
                        isShowingImportSheet = false
                        isShowingImportSummaryAlert = true
                    }
                    .disabled(importHTMLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .modernStackNavigation()
    }
}

private struct BookmarksGlassCardModifier: ViewModifier {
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
