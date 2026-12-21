import Foundation

#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

#if canImport(AVFoundation)
import AVFoundation
#endif

/// Navigation destinations pushed from the My Files Home Screen.
public enum FilesHomeSubpage: Hashable {
    case appFolder
    case category(DownloadCategory)
    case recentFiles
    case googleDrive
    case manageStorage
    case recycleBin
    case mediaLibrary(LIDLibrarySection)
}

// MARK: - Category Appearance Helpers

extension DownloadCategory {
    var tintColor: Color {
        switch self {
        case .videos: return .purple
        case .audio: return .indigo
        case .documents: return .orange
        case .archives: return .teal
        case .torrents: return .blue
        case .others: return .green
        }
    }
}

// MARK: - iOS Liquid Glass Surface Modifiers

struct LiquidGlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 24

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(.ultraThinMaterial, in: shape)
            .overlay(
                shape
                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 5)
    }
}

struct LiquidGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
            )
            .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
    }
}

extension View {
    func liquidGlassCard(cornerRadius: CGFloat = 24) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius))
    }

    func liquidGlassCapsule() -> some View {
        modifier(LiquidGlassCapsuleModifier())
    }
}

struct FilesGlassBackdrop: View {
    var body: some View {
        ZStack {
            #if canImport(UIKit)
            Color(UIColor.systemGroupedBackground)
            #else
            Color.clear
            #endif

            GeometryReader { geo in
                Circle()
                    .fill(Color.blue.opacity(0.11))
                    .frame(width: geo.size.width * 0.82, height: geo.size.width * 0.82)
                    .blur(radius: 72)
                    .offset(x: -geo.size.width * 0.25, y: -geo.size.height * 0.12)

                Circle()
                    .fill(Color.purple.opacity(0.09))
                    .frame(width: geo.size.width * 0.78, height: geo.size.width * 0.78)
                    .blur(radius: 76)
                    .offset(x: geo.size.width * 0.42, y: geo.size.height * 0.18)

                Circle()
                    .fill(Color.cyan.opacity(0.08))
                    .frame(width: geo.size.width * 0.72, height: geo.size.width * 0.72)
                    .blur(radius: 70)
                    .offset(x: geo.size.width * 0.05, y: geo.size.height * 0.58)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Universal File Row Thumbnail

struct FileThumbnailView: View {
    let url: URL
    let isDirectory: Bool
    let category: DownloadCategory
    var size: CGFloat = 40
    var cornerRadius: CGFloat = 10

    @State private var thumbnailImage: PlatformImage? = nil

    var body: some View {
        ZStack {
            if isDirectory {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.blue.opacity(0.14))
                Image(systemName: "folder.fill")
                    .scaledFont(size: size * 0.48, weight: .medium)
                    .foregroundColor(.blue)
            } else if let image = thumbnailImage {
                #if canImport(UIKit)
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if category == .videos {
                            Image(systemName: "play.fill")
                                .scaledFont(size: max(8, size * 0.2), weight: .bold)
                                .foregroundColor(.white)
                                .padding(3)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Circle())
                                .padding(3)
                        }
                    }
                #endif
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(category.tintColor.opacity(0.14))
                Image(systemName: category.iconName)
                    .scaledFont(size: size * 0.45, weight: .semibold)
                    .foregroundColor(category.tintColor)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .task(id: url.standardizedFileURL.path) {
            thumbnailImage = nil
            guard !isDirectory, thumbnailImage == nil else { return }
            #if canImport(UIKit)
            let image = await FileThumbnailManager.shared.thumbnail(
                for: url,
                targetSize: CGSize(width: size * 2.5, height: size * 2.5)
            )
            guard !Task.isCancelled else { return }
            thumbnailImage = image
            #endif
        }
    }
}

// MARK: - Thumbnail Tile for Recent Files

struct FilesRecentThumbnailTile: View {
    let entry: DownloadsDirectoryManager.DirectoryEntry
    let onTap: () -> Void

    @State private var thumbnailImage: PlatformImage? = nil

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: 92, height: 92)

                if let image = thumbnailImage {
                    #if canImport(UIKit)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 92, height: 92)
                        .clipped()
                    #endif
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: entry.category.iconName)
                            .scaledFont(size: 26, weight: .semibold)
                            .foregroundColor(entry.category.tintColor)
                    }
                    .frame(width: 92, height: 92)
                }

                if entry.category == .videos {
                    VStack {
                        Spacer()
                        HStack {
                            Image(systemName: "play.fill")
                                .scaledFont(size: 10, weight: .bold)
                                .foregroundColor(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                                .padding(6)
                            Spacer()
                        }
                        Spacer()
                    }
                    .frame(width: 92, height: 92)
                }

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.68)],
                    startPoint: .center,
                    endPoint: .bottom
                )
                .frame(width: 92, height: 92)

                Text(entry.name)
                    .scaledFont(size: 11, weight: .medium)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 7)
                    .padding(.bottom, 6)

                if entry.isHidden {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "eye.slash.fill")
                                .scaledFont(size: 10, weight: .semibold)
                                .foregroundColor(.white)
                                .padding(5)
                                .background(Color.black.opacity(0.55))
                                .clipShape(Circle())
                                .padding(5)
                        }
                        Spacer()
                    }
                    .frame(width: 92, height: 92)
                    .accessibilityLabel(L10n.tr("Hidden"))
                }
            }
            .frame(width: 92, height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .task(id: entry.id) {
            thumbnailImage = nil
            #if canImport(UIKit)
            let image = await FileThumbnailManager.shared.thumbnail(
                for: entry.url,
                targetSize: CGSize(width: 220, height: 220)
            )
            guard !Task.isCancelled else { return }
            thumbnailImage = image
            #endif
        }
    }
}

#if canImport(UIKit)
private typealias PlatformImage = UIImage
#else
private typealias PlatformImage = NSObject
#endif

// MARK: - Google Drive Sign-In Sheet & Browser

struct GoogleDriveConnectSheet: View {
    @ObservedObject var driveService: GoogleDriveService
    @Environment(\.dismiss) private var dismiss

    @State private var clientIDInput: String = ""
    @State private var manualTokenInput: String = ""
    @State private var showTokenMode: Bool = false

    var body: some View {
        NavigationView {
            Form {
                Section(
                    header: Text(L10n.tr("Connect Google Drive")),
                    footer: Text(L10n.tr("Sign in with your Google OAuth iOS Client ID to browse and download files from Google Drive directly into your app folder."))
                ) {
                    TextField(L10n.tr("Google OAuth iOS Client ID"), text: $clientIDInput)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled(true)

                    Button {
                        driveService.updateClientID(clientIDInput)
                        Task {
                            await driveService.signInWithGoogle()
                            if driveService.isSignedIn {
                                dismiss()
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if driveService.isBusy {
                                ProgressView()
                                    .padding(.trailing, 6)
                            }
                            Image(systemName: "person.badge.key.fill")
                            Text(L10n.tr("Sign in with Google"))
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(driveService.isBusy || clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Section {
                    DisclosureGroup(L10n.tr("Or Connect with Access Token"), isExpanded: $showTokenMode) {
                        SecureField(L10n.tr("Paste OAuth 2.0 Access Token"), text: $manualTokenInput)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled(true)

                        Button(L10n.tr("Connect with Token")) {
                            Task {
                                await driveService.connectWithAccessToken(manualTokenInput)
                                if driveService.isSignedIn {
                                    dismiss()
                                }
                            }
                        }
                        .disabled(driveService.isBusy || manualTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let err = driveService.errorMessage, !err.isEmpty {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
            }
            .navigationTitle(L10n.tr("Google Drive"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("Cancel")) { dismiss() }
                }
            }
            .onAppear {
                clientIDInput = driveService.clientID
            }
        }
        #if os(iOS)
        .navigationViewStyle(.stack)
        #endif
    }
}

struct GoogleDriveBrowserView: View {
    @ObservedObject var driveService: GoogleDriveService
    let destinationDirectory: URL
    let searchText: String
    let onDownloaded: (URL) -> Void

    @State private var downloadingFileID: String? = nil
    @State private var statusMessage: String? = nil
    @State private var showConnectSheet: Bool = false

    var displayedFiles: [GoogleDriveFile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return driveService.files }
        return driveService.files.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !driveService.isSignedIn {
                VStack(spacing: 16) {
                    Image(systemName: "externaldrive.badge.icloud")
                        .scaledFont(size: 46, weight: .light)
                        .foregroundColor(.blue)
                    Text(L10n.tr("Google Drive Not Connected"))
                        .font(.headline)
                    Text(L10n.tr("Connect your Google Drive account to browse folders and download files into your app storage."))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button {
                        showConnectSheet = true
                    } label: {
                        Text(L10n.tr("Connect Google Drive"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 11)
                            .background(Capsule().fill(Color.blue))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 10) {
                    if driveService.folderStack.count > 1 {
                        Button {
                            Task { await driveService.navigateUp() }
                        } label: {
                            Label(L10n.tr("Up"), systemImage: "chevron.left")
                                .font(.subheadline.weight(.semibold))
                        }
                    }

                    Text(driveService.folderStack.last?.name ?? "My Drive")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)

                    Spacer()

                    if driveService.isBusy {
                        ProgressView()
                            .scaleEffect(0.8)
                    }

                    Menu {
                        if let email = driveService.userEmail {
                            Text(email)
                        }
                        Button {
                            Task { await driveService.refreshAccountAndFiles() }
                        } label: {
                            Label(L10n.tr("Refresh"), systemImage: "arrow.clockwise")
                        }
                        Button(role: .destructive) {
                            driveService.signOut()
                        } label: {
                            Label(L10n.tr("Disconnect Google Drive"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.subheadline)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)

                if let msg = statusMessage ?? driveService.errorMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(driveService.errorMessage != nil ? .red : .blue)
                        .padding(.horizontal)
                        .padding(.bottom, 4)
                }

                List {
                    ForEach(displayedFiles) { file in
                        Button {
                            if file.isFolder {
                                Task { await driveService.openFolder(file) }
                            } else {
                                download(file)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: file.iconName)
                                    .foregroundColor(file.isFolder ? .blue : .secondary)
                                    .frame(width: 24)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    if !file.formattedSize.isEmpty {
                                        Text(file.formattedSize)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }

                                Spacer()

                                if downloadingFileID == file.id {
                                    ProgressView()
                                        .scaleEffect(0.8)
                                } else if file.isFolder {
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                } else {
                                    Image(systemName: "arrow.down.circle")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                #if os(iOS)
                .listStyle(.insetGrouped)
                #endif
            }
        }
        .sheet(isPresented: $showConnectSheet) {
            GoogleDriveConnectSheet(driveService: driveService)
        }
        .task(id: searchText) {
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
            } catch {
                return
            }
            guard driveService.isSignedIn else { return }
            await driveService.loadFolder(
                id: driveService.folderStack.last?.id ?? "root",
                searchQuery: searchText
            )
        }
    }

    private func download(_ file: GoogleDriveFile) {
        guard downloadingFileID == nil else { return }
        downloadingFileID = file.id
        statusMessage = "Downloading '\(file.name)'..."
        Task {
            do {
                let savedURL = try await driveService.downloadFile(file, to: destinationDirectory)
                downloadingFileID = nil
                statusMessage = "Saved '\(savedURL.lastPathComponent)' to App Storage."
                onDownloaded(savedURL)
            } catch {
                downloadingFileID = nil
                statusMessage = "Download failed: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Recycle Bin View

struct RecycleBinView: View {
    let baseDirectory: URL
    let searchText: String
    let onChanged: () -> Void
    var libraryStore: LIDLibraryStore? = nil

    @State private var items: [RecycleBinItem] = []
    @State private var showEmptyAlert: Bool = false
    @State private var feedbackMessage: String? = nil

    private var filteredItems: [RecycleBinItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return items }
        return items.filter { $0.originalName.lowercased().contains(q) }
    }

    private var totalBytes: Int64 {
        items.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var body: some View {
        List {
            if !items.isEmpty {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("%@ items in Recycle Bin", "\(items.count)"))
                                .font(.subheadline.weight(.semibold))
                            Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            showEmptyAlert = true
                        } label: {
                            Text(L10n.tr("Empty"))
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            if let msg = feedbackMessage {
                Section {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }

            if filteredItems.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "trash")
                            .scaledFont(size: 36, weight: .light)
                            .foregroundColor(.secondary)
                        Text(items.isEmpty ? L10n.tr("Recycle bin is empty") : L10n.tr("No matching deleted files"))
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                }
            } else {
                Section(header: Text(L10n.tr("Deleted Items"))) {
                    ForEach(filteredItems) { item in
                        HStack(spacing: 12) {
                            Image(systemName: item.isDirectory ? "folder.fill" : item.category.iconName)
                                .foregroundColor(item.isDirectory ? .blue : item.category.tintColor)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.originalName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                    Text("•")
                                    Text(item.deletedAt, style: .relative)
                                }
                                .font(.caption)
                                .foregroundColor(.secondary)
                            }

                            Spacer()

                            Button {
                                restore(item)
                            } label: {
                                Text(L10n.tr("Restore"))
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                permanentlyDelete(item)
                            } label: {
                                Label(L10n.tr("Delete"), systemImage: "trash.slash")
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                restore(item)
                            } label: {
                                Label(L10n.tr("Restore"), systemImage: "arrow.uturn.backward")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
        .onAppear { reload() }
        .alert(L10n.tr("Empty Recycle Bin?"), isPresented: $showEmptyAlert) {
            Button(L10n.tr("Cancel"), role: .cancel) {}
            Button(L10n.tr("Empty"), role: .destructive) {
                let previousItems = items
                do {
                    let res = try RecycleBinManager.emptyRecycleBin(in: baseDirectory)
                    feedbackMessage = "Permanently deleted \(res.deletedFileCount) items (\(ByteCountFormatter.string(fromByteCount: res.freedBytes, countStyle: .file)))."
                } catch {
                    feedbackMessage = "Could not empty Recycle Bin: \(error.localizedDescription)"
                }
                removeMetadataForPurgedItems(previousItems)
                reload()
                onChanged()
            }
        } message: {
            Text(L10n.tr("This will permanently remove all %@ items from the app's recycle bin.", "\(items.count)"))
        }
    }

    private func reload() {
        items = RecycleBinManager.listItems(in: baseDirectory)
    }

    private func restore(_ item: RecycleBinItem) {
        do {
            let restored = try RecycleBinManager.restore(item, in: baseDirectory)
            let original = baseDirectory.appendingPathComponent(
                item.originalRelativePath,
                isDirectory: item.isDirectory
            )
            libraryStore?.moveMetadata(from: original, to: restored)
            feedbackMessage = "Restored '\(restored.lastPathComponent)'."
            reload()
            onChanged()
        } catch {
            feedbackMessage = "Restore failed: \(error.localizedDescription)"
        }
    }

    private func permanentlyDelete(_ item: RecycleBinItem) {
        do {
            try RecycleBinManager.permanentlyDelete(item, in: baseDirectory)
            let original = baseDirectory.appendingPathComponent(
                item.originalRelativePath,
                isDirectory: item.isDirectory
            )
            libraryStore?.removeMetadata(for: original)
            feedbackMessage = "Permanently deleted '\(item.originalName)'."
            reload()
            onChanged()
        } catch {
            feedbackMessage = "Delete failed: \(error.localizedDescription)"
        }
    }

    private func removeMetadataForPurgedItems(_ previousItems: [RecycleBinItem]) {
        guard let libraryStore else { return }
        for item in previousItems {
            let trashedURL = RecycleBinManager.trashedURL(for: item, in: baseDirectory)
            guard !FileManager.default.fileExists(atPath: trashedURL.path) else { continue }
            let original = baseDirectory.appendingPathComponent(
                item.originalRelativePath,
                isDirectory: item.isDirectory
            )
            guard DownloadsDirectoryManager.isWithinDirectory(
                original,
                baseDirectory: baseDirectory
            ) else { continue }
            libraryStore.removeMetadata(for: original)
        }
    }
}
#endif
