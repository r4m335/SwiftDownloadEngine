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
    case favorites
    case recentFiles
    case manageStorage
    case recycleBin
    case mediaLibraryHome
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
        ScrollView {
            VStack(spacing: 12) {
                if !items.isEmpty {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.red.opacity(0.14))
                                .frame(width: 40, height: 40)
                            Image(systemName: "trash.fill")
                                .foregroundColor(.red)
                                .font(.subheadline.weight(.semibold))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("%@ items in Recycle Bin", "\(items.count)"))
                                .font(.subheadline.weight(.semibold))
                            Text(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            showEmptyAlert = true
                        } label: {
                            Text(L10n.tr("Empty"))
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.red)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.red.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(14)
                    .liquidGlassCard(cornerRadius: 20)
                }

                if let msg = feedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundColor(.blue)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .liquidGlassCard(cornerRadius: 14)
                }

                if filteredItems.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "trash")
                            .scaledFont(size: 36, weight: .light)
                            .foregroundColor(.secondary)
                        Text(items.isEmpty ? L10n.tr("Recycle bin is empty") : L10n.tr("No matching deleted files"))
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .liquidGlassCard(cornerRadius: 20)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("Deleted Items").uppercased())
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            .tracking(0.5)
                            .padding(.horizontal, 6)

                        LazyVStack(spacing: 10) {
                            ForEach(filteredItems) { item in
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill((item.isDirectory ? Color.blue : item.category.tintColor).opacity(0.14))
                                            .frame(width: 40, height: 40)
                                        Image(systemName: item.isDirectory ? "folder.fill" : item.category.iconName)
                                            .foregroundColor(item.isDirectory ? .blue : item.category.tintColor)
                                            .font(.subheadline.weight(.semibold))
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.originalName)
                                            .font(.subheadline.weight(.semibold))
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
                                            .foregroundColor(.accentColor)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .liquidGlassCard(cornerRadius: 18)
                                .contextMenu {
                                    Button {
                                        restore(item)
                                    } label: {
                                        Label(L10n.tr("Restore"), systemImage: "arrow.uturn.backward")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        permanentlyDelete(item)
                                    } label: {
                                        Label(L10n.tr("Delete Permanently"), systemImage: "trash.slash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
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
