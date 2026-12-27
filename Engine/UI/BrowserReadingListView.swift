#if canImport(SwiftUI)
import SwiftUI

public struct BrowserReadingListView: View {
    @ObservedObject var manager: BrowserReadingListManager
    public var onOpenOnline: ((ReadingListItem) -> Void)?
    public var onOpenOfflineReader: ((ReadingListItem, BrowserReaderArticle) -> Void)?
    public var onShare: ((ReadingListItem) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedFilter: ReadingListFilter = .all
    @State private var selectedCollectionID: UUID? = nil
    @State private var sortOrder: ReadingListSortOrder = .recentlyAdded
    @State private var selectedDetailItem: ReadingListItem? = nil
    @State private var isShowingSettings: Bool = false
    @State private var isShowingCollections: Bool = false

    public init(
        manager: BrowserReadingListManager,
        onOpenOnline: ((ReadingListItem) -> Void)? = nil,
        onOpenOfflineReader: ((ReadingListItem, BrowserReaderArticle) -> Void)? = nil,
        onShare: ((ReadingListItem) -> Void)? = nil
    ) {
        self.manager = manager
        self.onOpenOnline = onOpenOnline
        self.onOpenOfflineReader = onOpenOfflineReader
        self.onShare = onShare
    }

    private var selectedCollectionName: String {
        guard let id = selectedCollectionID,
              let col = manager.collections.first(where: { $0.id == id }) else {
            return "All Collections"
        }
        return col.name
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        let filtered = manager.filteredItems(
            searchText: searchText,
            filter: selectedFilter,
            collectionID: selectedCollectionID,
            sortOrder: sortOrder
        )

        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    compactControlsBar(totalCount: filtered.count)

                    if filtered.isEmpty {
                        emptyState
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 12) {
                                ForEach(filtered) { item in
                                    ReadingListRowCard(
                                        item: item,
                                        collections: manager.collections,
                                        onOpenDetails: { selectedDetailItem = item },
                                        onOpenArticle: { openItem(item) },
                                        onToggleRead: {
                                            if item.status == .completed {
                                                manager.markAsUnread(id: item.id)
                                            } else {
                                                manager.markAsRead(id: item.id)
                                            }
                                        },
                                        onToggleCollection: { collectionID in
                                            if item.collectionIDs.contains(collectionID) {
                                                manager.remove(articleID: item.id, fromCollection: collectionID)
                                            } else {
                                                manager.assign(articleID: item.id, toCollection: collectionID)
                                            }
                                        },
                                        onShare: { onShare?(item) },
                                        onDelete: { manager.removeArticle(id: item.id) }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 28)
                        }
                    }
                }
            }
            .navigationTitle("Reading List")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $searchText, prompt: "Search articles, domains, or text")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Section {
                            Picker("Sort By", selection: $sortOrder) {
                                ForEach(ReadingListSortOrder.allCases) { order in
                                    Text(order.rawValue).tag(order)
                                }
                            }
                        }

                        Section {
                            Button {
                                isShowingCollections = true
                            } label: {
                                Label("Manage Collections", systemImage: "folder.badge.gearshape")
                            }
                            Button {
                                isShowingSettings = true
                            } label: {
                                Label("Reading List Settings", systemImage: "gearshape")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Reading List Options")
                }
            }
        }
        .sheet(item: $selectedDetailItem) { item in
            BrowserReadingListDetailView(
                manager: manager,
                item: item,
                onOpenOnline: {
                    selectedDetailItem = nil
                    dismiss()
                    onOpenOnline?(item)
                },
                onOpenOffline: { article in
                    selectedDetailItem = nil
                    dismiss()
                    onOpenOfflineReader?(item, article)
                },
                onShare: { onShare?(item) }
            )
        }
        .sheet(isPresented: $isShowingCollections) {
            BrowserReadingListCollectionsView(manager: manager) { deletedID in
                if selectedCollectionID == deletedID {
                    selectedCollectionID = nil
                }
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            BrowserReadingListSettingsView(manager: manager)
        }
    }

    private func compactControlsBar(totalCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(totalCount) \(totalCount == 1 ? "article" : "articles")")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if selectedCollectionID != nil || selectedFilter != .all {
                    Button("Reset") {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedFilter = .all
                            selectedCollectionID = nil
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.accentColor)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            // Compact status filter glass chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([ReadingListFilter.all, .unread, .reading, .completed, .offlineAvailable]) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedFilter = filter
                            }
                        } label: {
                            Text(filterLabel(for: filter))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundColor(isSelected ? .white : .primary)
                                .background(
                                    isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? Color.clear : Color.primary.opacity(0.08), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            // Separate horizontal collection selector
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    collectionChip(title: "All", isSelected: selectedCollectionID == nil) {
                        selectedCollectionID = nil
                    }

                    ForEach(manager.collections) { col in
                        collectionChip(title: col.name, icon: "folder", isSelected: selectedCollectionID == col.id) {
                            selectedCollectionID = col.id
                        }
                    }

                    Button {
                        isShowingCollections = true
                    } label: {
                        Label("Manage", systemImage: "folder.badge.plus")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.04), in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func collectionChip(title: String, icon: String? = nil, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                action()
            }
        } label: {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.caption2)
                }
                Text(title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundColor(isSelected ? .accentColor : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func filterLabel(for filter: ReadingListFilter) -> String {
        switch filter {
        case .offlineAvailable: return "Offline"
        default: return filter.rawValue
        }
    }

    private var emptyState: some View {
        let info = emptyStateContent
        return VStack(spacing: 12) {
            Spacer()
            VStack(spacing: 12) {
                Image(systemName: info.icon)
                    .font(.system(size: 34, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 64, height: 64)
                    .background(Color.primary.opacity(0.06), in: Circle())
                Text(info.title)
                    .font(.headline)
                Text(info.message)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                if let actionTitle = info.actionTitle, let action = info.action {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Color.accentColor, in: Capsule())
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .modifier(ReadingListGlassCardModifier())
            .padding(.horizontal, 24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateContent: (icon: String, title: String, message: String, actionTitle: String?, action: (() -> Void)?) {
        if !trimmedSearch.isEmpty {
            return (
                "magnifyingglass",
                "No Search Results",
                "No saved articles match \"\(trimmedSearch)\". Try another keyword or domain.",
                "Clear Search",
                { searchText = "" }
            )
        }
        if selectedCollectionID != nil {
            return (
                "folder",
                "Empty Collection",
                "No articles in \"\(selectedCollectionName)\" match the current filter.",
                "Show All Collections",
                { selectedCollectionID = nil }
            )
        }
        if manager.items.isEmpty {
            return (
                "eyeglasses",
                "No Saved Articles",
                "Tap Add to Reading List from the browser menu to save articles for later or offline reading.",
                nil,
                nil
            )
        }
        switch selectedFilter {
        case .unread:
            return (
                "checkmark.circle",
                "No Unread Articles",
                "You're all caught up. Every saved article has been started or completed.",
                "Show All Articles",
                { selectedFilter = .all }
            )
        case .offlineAvailable:
            return (
                "arrow.down.circle",
                "Offline Content Unavailable",
                "Saved articles with downloaded offline copies will appear here.",
                "Show All Articles",
                { selectedFilter = .all }
            )
        case .reading:
            return (
                "book",
                "Nothing in Progress",
                "Articles you've started reading will show up here with your progress.",
                "Show All Articles",
                { selectedFilter = .all }
            )
        case .completed:
            return (
                "checkmark.seal",
                "No Completed Articles",
                "Articles you finish reading will be listed here.",
                "Show All Articles",
                { selectedFilter = .all }
            )
        case .all:
            return (
                "eyeglasses",
                "No Saved Articles",
                "Tap Add to Reading List from the browser menu to save articles for later or offline reading.",
                nil,
                nil
            )
        default:
            return (
                "tray",
                "No Matching Articles",
                "No saved articles match the selected filter.",
                "Show All Articles",
                { selectedFilter = .all }
            )
        }
    }

    private func openItem(_ item: ReadingListItem) {
        if let offlineArticle = manager.loadOfflineReaderArticle(for: item),
           let onOpenOfflineReader {
            dismiss()
            onOpenOfflineReader(item, offlineArticle)
        } else {
            dismiss()
            onOpenOnline?(item)
        }
    }
}

private struct ReadingListRowCard: View {
    let item: ReadingListItem
    let collections: [ReadingListCollection]
    let onOpenDetails: () -> Void
    let onOpenArticle: () -> Void
    let onToggleRead: () -> Void
    let onToggleCollection: (UUID) -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Image(systemName: "globe")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(item.domain)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Text("·")
                            .foregroundColor(.secondary.opacity(0.6))
                        if let mins = item.estimatedReadingTime {
                            Text("\(mins) min")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        } else {
                            Text(item.dateAdded.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(item.status.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(statusColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(statusColor.opacity(0.14), in: Capsule())

                        if item.offlineStatus == .available {
                            Label("Offline", systemImage: "arrow.down.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.green)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let thumbnailURL = item.thumbnailURL {
                    AsyncImage(url: thumbnailURL) { phase in
                        if case .success(let image) = phase {
                            image
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                                .overlay(
                                    Image(systemName: "doc.text")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                )
                        }
                    }
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            if item.readingProgress > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: item.readingProgress)
                        .tint(statusColor)
                    Text("\(item.progressPercent)%")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ReadingListGlassCardModifier())
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture(perform: onOpenDetails)
        .contextMenu {
            Button(action: onOpenArticle) {
                Label("Open Article", systemImage: "safari")
            }
            Button(action: onToggleRead) {
                Label(
                    item.status == .completed ? "Mark as Unread" : "Mark as Read",
                    systemImage: item.status == .completed ? "circle" : "checkmark.circle"
                )
            }
            if !collections.isEmpty {
                Menu {
                    ForEach(collections) { col in
                        let assigned = item.collectionIDs.contains(col.id)
                        Button {
                            onToggleCollection(col.id)
                        } label: {
                            Label(col.name, systemImage: assigned ? "checkmark" : "folder")
                        }
                    }
                } label: {
                    Label("Collections", systemImage: "folder")
                }
            }
            Button(action: onShare) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .unread: return .blue
        case .reading: return .orange
        case .completed: return .green
        }
    }
}

public struct BrowserReadingListCollectionsView: View {
    @ObservedObject var manager: BrowserReadingListManager
    public var onCollectionDeleted: ((UUID) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var newCollectionName: String = ""
    @State private var collectionToRename: ReadingListCollection? = nil
    @State private var renameText: String = ""

    public init(
        manager: BrowserReadingListManager,
        onCollectionDeleted: ((UUID) -> Void)? = nil
    ) {
        self.manager = manager
        self.onCollectionDeleted = onCollectionDeleted
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Create Collection Glass Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text("NEW COLLECTION")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            HStack(spacing: 10) {
                                TextField("Collection name", text: $newCollectionName)
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .onSubmit { createCollection() }

                                Button("Add") {
                                    createCollection()
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(
                                    newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        ? Color.accentColor.opacity(0.4)
                                        : Color.accentColor,
                                    in: Capsule()
                                )
                                .buttonStyle(.plain)
                                .disabled(newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(16)
                        .modifier(ReadingListGlassCardModifier())

                        if manager.collections.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.title2)
                                    .foregroundColor(.secondary)
                                Text("No Collections Yet")
                                    .font(.subheadline.weight(.semibold))
                                Text("Organize saved articles into custom groups.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(24)
                            .modifier(ReadingListGlassCardModifier())
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(manager.collections.enumerated()), id: \.element.id) { index, col in
                                    let count = manager.items.filter { $0.collectionIDs.contains(col.id) }.count
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill")
                                            .foregroundColor(.accentColor)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(col.name)
                                                .font(.subheadline.weight(.semibold))
                                            Text("\(count) \(count == 1 ? "article" : "articles")")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Button {
                                            collectionToRename = col
                                            renameText = col.name
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.secondary)
                                                .frame(width: 32, height: 32)
                                                .background(Color.primary.opacity(0.06), in: Circle())
                                        }
                                        .buttonStyle(.plain)

                                        Button(role: .destructive) {
                                            manager.deleteCollection(id: col.id, deleteArticles: false)
                                            onCollectionDeleted?(col.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.red)
                                                .frame(width: 32, height: 32)
                                                .background(Color.red.opacity(0.10), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 14)

                                    if index < manager.collections.count - 1 {
                                        Divider().opacity(0.5).padding(.leading, 44)
                                    }
                                }
                            }
                            .modifier(ReadingListGlassCardModifier())
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Collections")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Rename Collection",
                isPresented: Binding(
                    get: { collectionToRename != nil },
                    set: { if !$0 { collectionToRename = nil } }
                )
            ) {
                TextField("Collection Name", text: $renameText)
                Button("Save") {
                    if let col = collectionToRename {
                        manager.renameCollection(id: col.id, newName: renameText)
                    }
                    collectionToRename = nil
                }
                Button("Cancel", role: .cancel) {
                    collectionToRename = nil
                }
            }
        }
    }

    private func createCollection() {
        let trimmed = newCollectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        _ = manager.createCollection(name: trimmed)
        newCollectionName = ""
    }
}

public struct BrowserReadingListDetailView: View {
    @ObservedObject var manager: BrowserReadingListManager
    let item: ReadingListItem
    let onOpenOnline: () -> Void
    let onOpenOffline: (BrowserReaderArticle) -> Void
    let onShare: () -> Void

    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        let current = manager.items.first(where: { $0.id == item.id }) ?? item
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(current.title)
                                .font(.headline)
                            Label(current.domain, systemImage: "globe")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if let desc = current.description, !desc.isEmpty {
                                Text(desc)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.top, 2)
                            }
                            Divider().opacity(0.5)
                            HStack {
                                Text("Added")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(current.dateAdded.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.secondary)
                            }
                            if let mins = current.estimatedReadingTime {
                                HStack {
                                    Text("Estimated Time")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Text("\(mins) min read")
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(ReadingListGlassCardModifier())

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(current.status.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(statusColor(for: current.status))
                                Spacer()
                                Text("\(current.progressPercent)%")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            ProgressView(value: current.readingProgress)
                                .tint(statusColor(for: current.status))

                            Button {
                                if current.status == .completed {
                                    manager.markAsUnread(id: current.id)
                                } else {
                                    manager.markAsRead(id: current.id)
                                }
                            } label: {
                                Label(
                                    current.status == .completed ? "Mark as Unread" : "Mark as Completed",
                                    systemImage: current.status == .completed ? "circle" : "checkmark.circle"
                                )
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .modifier(ReadingListGlassCardModifier())

                        VStack(spacing: 10) {
                            Button(action: onOpenOnline) {
                                Label("Open in Browser", systemImage: "safari")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            if let offline = manager.loadOfflineReaderArticle(for: current) {
                                Divider().opacity(0.5)
                                Button {
                                    onOpenOffline(offline)
                                } label: {
                                    Label("Read Offline Copy", systemImage: "arrow.down.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.green)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                Divider().opacity(0.5)
                                Button(role: .destructive) {
                                    manager.removeOfflineCopy(for: current.id)
                                } label: {
                                    Label("Remove Offline Copy", systemImage: "trash")
                                        .font(.subheadline)
                                        .foregroundColor(.red)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }

                            Divider().opacity(0.5)
                            Button(action: onShare) {
                                Label("Share Article", systemImage: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .modifier(ReadingListGlassCardModifier())

                        VStack(alignment: .leading, spacing: 10) {
                            Text("COLLECTIONS")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            if manager.collections.isEmpty {
                                Text("No collections yet. Create one from Manage Collections.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            } else {
                                ForEach(manager.collections) { col in
                                    let assigned = current.collectionIDs.contains(col.id)
                                    Button {
                                        if assigned {
                                            manager.remove(articleID: current.id, fromCollection: col.id)
                                        } else {
                                            manager.assign(articleID: current.id, toCollection: col.id)
                                        }
                                    } label: {
                                        HStack {
                                            Label(col.name, systemImage: "folder")
                                                .foregroundColor(.primary)
                                            Spacer()
                                            if assigned {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundColor(.accentColor)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(ReadingListGlassCardModifier())

                        Button(role: .destructive) {
                            manager.removeArticle(id: current.id)
                            dismiss()
                        } label: {
                            Label("Remove from Reading List", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.red.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(16)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Article Details")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func statusColor(for status: ReadingListStatus) -> Color {
        switch status {
        case .unread: return .blue
        case .reading: return .orange
        case .completed: return .green
        }
    }
}

public struct BrowserReadingListSettingsView: View {
    @ObservedObject var manager: BrowserReadingListManager
    @Environment(\.dismiss) private var dismiss

    public init(manager: BrowserReadingListManager) {
        self.manager = manager
    }

    public var body: some View {
        let storageText = ByteCountFormatter.string(fromByteCount: manager.offlineStorageBytes(), countStyle: .file)
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("READING PREFERENCES")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            Toggle(isOn: Binding(
                                get: { manager.preferences.autoSaveOfflineOnAdd },
                                set: { val in
                                    var copy = manager.preferences
                                    copy.autoSaveOfflineOnAdd = val
                                    manager.savePreferences(copy)
                                }
                            )) {
                                Label("Save offline copy automatically", systemImage: "arrow.down.doc")
                                    .font(.subheadline)
                            }

                            Divider().opacity(0.5)

                            Toggle(isOn: Binding(
                                get: { manager.preferences.suggestCompletionNearEnd },
                                set: { val in
                                    var copy = manager.preferences
                                    copy.suggestCompletionNearEnd = val
                                    manager.savePreferences(copy)
                                }
                            )) {
                                Label("Suggest completion near end", systemImage: "checkmark.circle")
                                    .font(.subheadline)
                            }

                            Text("Offline copies let you read saved articles without an internet connection.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(16)
                        .modifier(ReadingListGlassCardModifier())

                        VStack(alignment: .leading, spacing: 12) {
                            Text("OFFLINE STORAGE")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)

                            HStack {
                                Label("Used Storage", systemImage: "internaldrive")
                                    .font(.subheadline)
                                Spacer()
                                Text(storageText)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.secondary)
                            }

                            Divider().opacity(0.5)

                            Button(role: .destructive) {
                                manager.clearAllOfflineCopies()
                            } label: {
                                Label("Clear All Offline Copies", systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(16)
                        .modifier(ReadingListGlassCardModifier())
                    }
                    .padding(16)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Reading List Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ReadingListGlassCardModifier: ViewModifier {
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
