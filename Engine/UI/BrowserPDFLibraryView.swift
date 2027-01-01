#if canImport(SwiftUI)
import SwiftUI
import UniformTypeIdentifiers
#if canImport(PDFKit)
import PDFKit
#endif
#if canImport(UIKit)
import UIKit
#endif

public struct BrowserPDFLibraryView: View {
    public let store: BrowserPDFLibraryStore
    private let appFilesDirectory: URL?
    private let createdPDFDirectory: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var section: BrowserPDFLibrarySection = .all
    @State private var entries: [BrowserPDFLibraryEntry] = []
    @State private var folders: [BrowserPDFLibraryFolder] = []
    @State private var showingImporter = false
    @State private var showingImageImporter = false
    @State private var showingNewFolder = false
    @State private var newFolderName = ""
    @State private var renameEntry: BrowserPDFLibraryEntry?
    @State private var renameText = ""
    @State private var selectedEntry: BrowserPDFLibraryEntry?
    @State private var activeAccess: BrowserPDFAccess?
    @State private var infoEntry: BrowserPDFLibraryEntry?
    @State private var errorMessage: String?
    @State private var shareURL: URL?
    @State private var shareAccess: BrowserPDFAccess?
    @State private var searchText: String = ""
    @State private var isTopChromeHidden: Bool = false
    @State private var lastScrollOffset: CGFloat = 0

    private var filteredEntries: [BrowserPDFLibraryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter {
            $0.title.lowercased().contains(q) || $0.fileURL.lastPathComponent.lowercased().contains(q)
        }
    }

    public init(
        store: BrowserPDFLibraryStore = BrowserPDFLibraryStore(),
        appFilesDirectory: URL? = nil,
        createdPDFDirectory: URL? = BrowserPDFStorage().directoryURL
    ) {
        self.store = store
        self.appFilesDirectory = appFilesDirectory
        self.createdPDFDirectory = createdPDFDirectory
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    if !isTopChromeHidden {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    TextField("Search PDFs", text: $searchText)
                                        .font(.subheadline)
                                        #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                        #endif
                                        .disableAutocorrection(true)
                                    if !searchText.isEmpty {
                                        Button {
                                            searchText = ""
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.subheadline)
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule()

                                Menu {
                                    Button {
                                        showingImporter = true
                                    } label: {
                                        Label("Import PDF", systemImage: "doc.badge.plus")
                                    }
                                    #if canImport(PDFKit)
                                    Button {
                                        showingImageImporter = true
                                    } label: {
                                        Label("Convert Images to PDF", systemImage: "photo.on.rectangle.angled")
                                    }
                                    #endif
                                    Divider()
                                    Button {
                                        showingNewFolder = true
                                    } label: {
                                        Label("New Folder", systemImage: "folder.badge.plus")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .frame(width: 36, height: 36)
                                        .liquidGlassCircle()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("PDF Library Actions")
                            }

                            Picker("PDF Library", selection: $section) {
                                ForEach(BrowserPDFLibrarySection.allCases) { value in
                                    Text(value.rawValue.capitalized).tag(value)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    ScrollView {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: PDFLibraryScrollOffsetKey.self,
                                value: geo.frame(in: .named("pdfLibraryScroll")).minY
                            )
                        }
                        .frame(height: 0)

                        VStack(alignment: .leading, spacing: 12) {
                            if !folders.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                                        NavigationLink {
                                            folderContents(folder)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "folder.fill")
                                                    .foregroundColor(.accentColor)
                                                Text(folder.name)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundColor(.primary)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundColor(.secondary.opacity(0.6))
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button("Rename") {
                                                renameEntry = nil
                                                renameText = folder.name
                                                renameFolderTarget = folder
                                            }
                                            Button("Delete Folder", role: .destructive) {
                                                perform { try store.deleteFolder(id: folder.id) }
                                            }
                                        }

                                        if index < folders.count - 1 {
                                            Divider().opacity(0.5).padding(.leading, 44)
                                        }
                                    }
                                }
                                .modifier(PDFLibraryGlassCardModifier())
                            }

                            if filteredEntries.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "doc.richtext")
                                        .font(.system(size: 32))
                                        .foregroundColor(.secondary)
                                    Text(searchText.isEmpty ? "No PDFs in this section." : "No matching PDFs.")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(28)
                                .modifier(PDFLibraryGlassCardModifier())
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                                        entryRow(entry)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 10)
                                        if index < filteredEntries.count - 1 {
                                            Divider().opacity(0.5).padding(.leading, 68)
                                        }
                                    }
                                }
                                .modifier(PDFLibraryGlassCardModifier())
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .coordinateSpace(name: "pdfLibraryScroll")
                    .onPreferenceChange(PDFLibraryScrollOffsetKey.self) { offset in
                        let delta = offset - lastScrollOffset
                        if offset >= -4 {
                            if isTopChromeHidden {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                    isTopChromeHidden = false
                                }
                            }
                        } else if delta < -10 && !isTopChromeHidden && searchText.isEmpty {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isTopChromeHidden = true
                            }
                        } else if delta > 10 && isTopChromeHidden {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isTopChromeHidden = false
                            }
                        }
                        lastScrollOffset = offset
                    }
                }
            }
            .navigationTitle("PDF Library")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear(perform: reload)
            .onChange(of: section) { _ in reload() }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: true
            ) { result in
                do {
                    guard case .success(let urls) = result else { return }
                    for url in urls {
                        let isDownloaded = appFilesDirectory.map {
                            url.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/")
                        } ?? false
                        let isCreated = createdPDFDirectory.map {
                            url.standardizedFileURL.path.hasPrefix($0.standardizedFileURL.path + "/")
                        } ?? false
                        _ = try store.addReference(
                            to: url,
                            source: isDownloaded ? .downloaded : (isCreated ? .created : .imported),
                            requiresPersistentAccess: !isDownloaded && !isCreated
                        )
                    }
                    reload()
                } catch {
                    showError(error)
                }
            }
            #if canImport(PDFKit)
            .fileImporter(
                isPresented: $showingImageImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: true
            ) { result in
                do {
                    guard case .success(let urls) = result, !urls.isEmpty else { return }
                    let pdf = try BrowserPDFDocumentOperations.createPDFFromImages(urls)
                    let baseDir = createdPDFDirectory ?? BrowserPDFStorage().directoryURL
                    try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
                    let formatter = DateFormatter()
                    formatter.dateFormat = "yyyy-MM-dd_HHmmss"
                    let destURL = baseDir.appendingPathComponent("Images_\(formatter.string(from: Date())).pdf")
                    try BrowserPDFDocumentOperations.export(pdf, to: destURL, overwriting: true)
                    _ = try store.addReference(
                        to: destURL,
                        source: .created,
                        requiresPersistentAccess: false
                    )
                    reload()
                } catch {
                    showError(error)
                }
            }
            #endif
            .alert("New PDF Folder", isPresented: $showingNewFolder) {
                TextField("Folder name", text: $newFolderName)
                Button("Create") {
                    perform { _ = try store.createFolder(named: newFolderName) }
                    newFolderName = ""
                }
                Button("Cancel", role: .cancel) { newFolderName = "" }
            }
            .alert("Rename", isPresented: Binding(
                get: { renameEntry != nil || renameFolderTarget != nil },
                set: { if !$0 { renameEntry = nil; renameFolderTarget = nil } }
            )) {
                TextField("Name", text: $renameText)
                Button("Save") {
                    if let entry = renameEntry {
                        perform { try store.rename(entryID: entry.id, to: renameText) }
                    } else if let folder = renameFolderTarget {
                        perform { try store.renameFolder(id: folder.id, to: renameText) }
                    }
                    renameEntry = nil
                    renameFolderTarget = nil
                }
                Button("Cancel", role: .cancel) { renameEntry = nil; renameFolderTarget = nil }
            }
            .alert("PDF Library", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .sheet(item: $selectedEntry, onDismiss: { activeAccess = nil }) { entry in
                if let activeAccess {
                    BrowserPDFPreviewView(
                        pdfURL: activeAccess.url,
                        title: entry.title,
                        initialPage: entry.lastPage,
                        initialZoomScale: entry.lastZoomScale,
                        securityScopedAccess: activeAccess,
                        onReadingPositionChanged: { page, zoom in
                            try? store.updateReadingPosition(entryID: entry.id, page: page, zoomScale: zoom)
                            reload()
                        }
                    )
                }
            }
            .sheet(item: $infoEntry) { entry in
                BrowserPDFInfoView(entry: entry)
            }
            .sheet(item: Binding<IdentifiableURL?>(
                get: { shareURL.map { IdentifiableURL(url: $0) } },
                set: { shareURL = $0?.url }
            ), onDismiss: { shareAccess = nil }) { item in
                BrowserShareSheet(items: [item.url])
            }
        }
        #if os(iOS)
        .navigationViewStyle(.stack)
        #endif
    }

    @State private var renameFolderTarget: BrowserPDFLibraryFolder?

    @ViewBuilder
    private func folderContents(_ folder: BrowserPDFLibraryFolder) -> some View {
        let folderEntries = store.loadEntries().filter { $0.folderID == folder.id }
        ZStack {
            FilesGlassBackdrop()
                .ignoresSafeArea()

            ScrollView {
                if folderEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text("No PDFs in this folder.")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(28)
                    .modifier(PDFLibraryGlassCardModifier())
                    .padding(16)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(folderEntries.enumerated()), id: \.element.id) { index, entry in
                            entryRow(entry)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                            if index < folderEntries.count - 1 {
                                Divider().opacity(0.5).padding(.leading, 68)
                            }
                        }
                    }
                    .modifier(PDFLibraryGlassCardModifier())
                    .padding(16)
                }
            }
        }
        .navigationTitle(folder.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func entryRow(_ entry: BrowserPDFLibraryEntry) -> some View {
        Button {
            do {
                activeAccess = try store.openAccess(for: entry.id)
                selectedEntry = entry
            } catch {
                showError(error)
            }
        } label: {
            HStack(spacing: 12) {
                BrowserPDFThumbnail(entry: entry, store: store)
                    .frame(width: 42, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .foregroundColor(.primary)
                    Text("\(entry.pageCount) pages • \(ByteCountFormatter.string(fromByteCount: entry.fileSizeBytes, countStyle: .file))")
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundColor(.secondary)
                    Text(entry.source.rawValue.capitalized)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                if entry.isFavorite {
                    Image(systemName: "star.fill").foregroundColor(.yellow)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.isFavorite ? "Remove Favorite" : "Favorite") {
                perform { try store.setFavorite(entryID: entry.id, isFavorite: !entry.isFavorite) }
            }
            Button("Rename") {
                renameEntry = entry
                renameText = entry.title
            }
            Menu("Move to Folder") {
                Button("No Folder") {
                    perform { try store.move(entryID: entry.id, to: nil) }
                }
                ForEach(folders) { folder in
                    Button(folder.name) {
                        perform { try store.move(entryID: entry.id, to: folder.id) }
                    }
                }
            }
            Button("Document Info") { infoEntry = entry }
            Button("Share") {
                do {
                    shareAccess = try store.openAccess(for: entry.id)
                    share(url: shareAccess?.url ?? entry.fileURL)
                } catch {
                    showError(error)
                }
            }
            Button("Remove from Library", role: .destructive) {
                perform { try store.removeFromLibrary(entryID: entry.id) }
            }
        }
    }

    private func share(url: URL) {
        shareURL = url
    }

    private func reload() {
        _ = store.syncAppStoragePDFs(
            appFilesDirectory: appFilesDirectory,
            createdPDFDirectory: createdPDFDirectory
        )
        entries = store.entries(in: section)
        folders = store.loadFolders()
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            reload()
        } catch {
            showError(error)
        }
    }

    private func showError(_ error: Error) {
        guard let libraryError = error as? BrowserPDFLibraryError else {
            errorMessage = "The PDF library could not complete that action."
            return
        }
        switch libraryError {
        case BrowserPDFLibraryError.invalidPDF:
            errorMessage = "This file is not a readable PDF."
        case BrowserPDFLibraryError.cannotRetainExternalAccess:
            errorMessage = "Access to this file could not be saved. It was not added to the library."
        case BrowserPDFLibraryError.unavailable:
            errorMessage = "This PDF is no longer available. Choose it again from Files."
        default:
            errorMessage = "The PDF library could not complete that action."
        }
    }
}

private struct BrowserPDFInfoView: View {
    let entry: BrowserPDFLibraryEntry

    var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 12) {
                        infoRow("Name", entry.title)
                        Divider().opacity(0.5)
                        infoRow("Pages", "\(entry.pageCount)")
                        Divider().opacity(0.5)
                        infoRow("Size", ByteCountFormatter.string(fromByteCount: entry.fileSizeBytes, countStyle: .file))
                        Divider().opacity(0.5)
                        infoRow("Added", entry.addedAt.formatted(date: .abbreviated, time: .shortened))
                        Divider().opacity(0.5)
                        infoRow("Source", entry.source.rawValue.capitalized)
                        if let author = entry.author, !author.isEmpty {
                            Divider().opacity(0.5)
                            infoRow("Author", author)
                        }
                        if let subject = entry.subject, !subject.isEmpty {
                            Divider().opacity(0.5)
                            infoRow("Subject", subject)
                        }
                    }
                    .padding(16)
                    .modifier(PDFLibraryGlassCardModifier())
                    .padding(16)
                }
            }
            .navigationTitle("Document Info")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct PDFLibraryScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct PDFLibraryGlassCardModifier: ViewModifier {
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

private struct BrowserPDFThumbnail: View {
    let entry: BrowserPDFLibraryEntry
    let store: BrowserPDFLibraryStore

    var body: some View {
        #if canImport(PDFKit) && canImport(UIKit)
        if let access = try? store.openAccess(for: entry.id),
           let page = PDFDocument(url: access.url)?.page(at: 0),
           let image = page.thumbnail(of: CGSize(width: 84, height: 112), for: .cropBox).cgImage {
            Image(uiImage: UIImage(cgImage: image))
                .resizable()
                .scaledToFit()
                .background(Color.secondary.opacity(0.1))
        } else {
            Image(systemName: "doc.richtext").resizable().scaledToFit().padding(8)
        }
        #else
        Image(systemName: "doc.richtext").resizable().scaledToFit().padding(8)
        #endif
    }
}
#endif
