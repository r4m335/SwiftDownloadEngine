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
            VStack(spacing: 0) {
                Picker("PDF Library", selection: $section) {
                    ForEach(BrowserPDFLibrarySection.allCases) { value in
                        Text(value.rawValue.capitalized).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                List {
                    if !folders.isEmpty {
                        Section("Folders") {
                            ForEach(folders) { folder in
                                NavigationLink {
                                    folderContents(folder)
                                } label: {
                                    Label(folder.name, systemImage: "folder")
                                }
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
                            }
                        }
                    }

                    Section(section.rawValue.capitalized) {
                        if entries.isEmpty {
                            Text("No PDFs in this section.")
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(entries) { entry in
                                entryRow(entry)
                            }
                            .onDelete { offsets in
                                let ids = Set(offsets.map { entries[$0].id })
                                perform { try store.removeFromLibrary(entryIDs: ids) }
                            }
                        }
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
            }
            .navigationTitle("PDF Library")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showingNewFolder = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                    .accessibilityLabel("Create folder")
                    Button {
                        showingImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Import PDF")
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
        List(store.loadEntries().filter { $0.folderID == folder.id }) { entry in
            entryRow(entry)
        }
        .navigationTitle(folder.name)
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
            List {
                infoRow("Name", entry.title)
                infoRow("Pages", "\(entry.pageCount)")
                infoRow("Size", ByteCountFormatter.string(fromByteCount: entry.fileSizeBytes, countStyle: .file))
                infoRow("Added", entry.addedAt.formatted(date: .abbreviated, time: .shortened))
                infoRow("Source", entry.source.rawValue.capitalized)
                if let author = entry.author, !author.isEmpty {
                    infoRow("Author", author)
                }
                if let subject = entry.subject, !subject.isEmpty {
                    infoRow("Subject", subject)
                }
            }
            .navigationTitle("Document Info")
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.secondary).multilineTextAlignment(.trailing)
        }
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
