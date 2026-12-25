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
    @State private var isCreatingCollection: Bool = false
    @State private var newCollectionName: String = ""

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

    private var groupedBackgroundColor: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    public var body: some View {
        let filtered = manager.filteredItems(
            searchText: searchText,
            filter: selectedFilter,
            collectionID: selectedCollectionID,
            sortOrder: sortOrder
        )

        NavigationView {
            VStack(spacing: 0) {
                compactControlsBar

                if filtered.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(filtered) { item in
                            ReadingListRowCard(
                                item: item,
                                onOpen: { openItem(item) },
                                onToggleRead: {
                                    if item.status == .completed {
                                        manager.markAsUnread(id: item.id)
                                    } else {
                                        manager.markAsRead(id: item.id)
                                    }
                                },
                                onShowDetails: { selectedDetailItem = item },
                                onShare: { onShare?(item) }
                            )
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                manager.removeArticle(id: filtered[idx].id)
                            }
                        }
                    }
                    #if os(iOS)
                    .listStyle(.insetGrouped)
                    #endif
                }
            }
            .background(groupedBackgroundColor)
            .navigationTitle("Reading List")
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

                        Section("Collections") {
                            Button {
                                isCreatingCollection = true
                            } label: {
                                Label("New Collection", systemImage: "folder.badge.plus")
                            }
                        }

                        Section {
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
        .sheet(isPresented: $isShowingSettings) {
            BrowserReadingListSettingsView(manager: manager)
        }
        .alert("New Collection", isPresented: $isCreatingCollection) {
            TextField("Collection Name", text: $newCollectionName)
            Button("Create") {
                _ = manager.createCollection(name: newCollectionName)
                newCollectionName = ""
            }
            Button("Cancel", role: .cancel) { newCollectionName = "" }
        }
    }

    private var compactControlsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([ReadingListFilter.all, .unread, .reading, .completed, .offlineAvailable]) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            selectedFilter = filter
                        } label: {
                            Text(filterLabel(for: filter))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                                    in: Capsule()
                                )
                                .foregroundColor(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if !manager.collections.isEmpty || selectedCollectionID != nil {
                HStack {
                    Menu {
                        Button {
                            selectedCollectionID = nil
                        } label: {
                            Label("All Collections", systemImage: selectedCollectionID == nil ? "checkmark" : "")
                        }

                        if !manager.collections.isEmpty {
                            Divider()
                            ForEach(manager.collections) { col in
                                Button {
                                    selectedCollectionID = col.id
                                } label: {
                                    Label(col.name, systemImage: selectedCollectionID == col.id ? "checkmark" : "folder")
                                }
                            }
                        }

                        Divider()
                        Button {
                            isCreatingCollection = true
                        } label: {
                            Label("New Collection", systemImage: "folder.badge.plus")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "folder")
                                .font(.caption2)
                            Text(selectedCollectionName)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .foregroundColor(selectedCollectionID == nil ? .secondary : .accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Filter by collection")

                    Spacer()
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 8)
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
            Image(systemName: info.icon)
                .font(.system(size: 38))
                .foregroundColor(.secondary)
            Text(info.title)
                .font(.headline)
            Text(info.message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            if let actionTitle = info.actionTitle, let action = info.action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
            }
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
                "No Offline Articles",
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
    let onOpen: () -> Void
    let onToggleRead: () -> Void
    let onShowDetails: () -> Void
    let onShare: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Text(item.domain)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if let mins = item.estimatedReadingTime {
                            Text("· \(mins) min")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(item.status.rawValue)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(statusColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(statusColor.opacity(0.14), in: Capsule())

                        if item.offlineStatus == .available {
                            Label("Offline", systemImage: "arrow.down.circle.fill")
                                .font(.caption2.weight(.medium))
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
                            Color.clear
                        }
                    }
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            if item.readingProgress > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: item.readingProgress)
                        .tint(statusColor)
                    Text("\(item.progressPercent)%")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Button(action: onOpen) {
                Label("Open Article", systemImage: "safari")
            }
            Button(action: onToggleRead) {
                Label(
                    item.status == .completed ? "Mark as Unread" : "Mark as Read",
                    systemImage: item.status == .completed ? "circle" : "checkmark.circle"
                )
            }
            Button(action: onShowDetails) {
                Label("Details & Collections", systemImage: "info.circle")
            }
            Button(action: onShare) {
                Label("Share", systemImage: "square.and.arrow.up")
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
            Form {
                Section("Article Information") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(current.title)
                            .font(.headline)
                        Text(current.domain)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        if let desc = current.description, !desc.isEmpty {
                            Text(desc)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 2)

                    HStack {
                        Text("Added")
                        Spacer()
                        Text(current.dateAdded.formatted(date: .abbreviated, time: .shortened))
                            .foregroundColor(.secondary)
                    }

                    if let mins = current.estimatedReadingTime {
                        HStack {
                            Text("Estimated Time")
                            Spacer()
                            Text("\(mins) min read")
                                .foregroundColor(.secondary)
                        }
                    }
                }

                Section("Reading Progress") {
                    VStack(alignment: .leading, spacing: 8) {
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
                    }
                    .padding(.vertical, 2)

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
                    }
                }

                Section("Online & Offline") {
                    Button(action: onOpenOnline) {
                        Label("Open in Browser", systemImage: "safari")
                    }

                    if let offline = manager.loadOfflineReaderArticle(for: current) {
                        Button {
                            onOpenOffline(offline)
                        } label: {
                            Label("Read Offline Copy", systemImage: "arrow.down.circle.fill")
                        }
                        Button(role: .destructive) {
                            manager.removeOfflineCopy(for: current.id)
                        } label: {
                            Label("Remove Offline Copy", systemImage: "trash")
                        }
                    }

                    Button(action: onShare) {
                        Label("Share Article", systemImage: "square.and.arrow.up")
                    }
                }

                Section("Collections") {
                    if manager.collections.isEmpty {
                        Text("No collections yet. Create one from the Reading List menu.")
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
                                        Image(systemName: "checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundColor(.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        manager.removeArticle(id: current.id)
                        dismiss()
                    } label: {
                        Label("Remove from Reading List", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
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
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { manager.preferences.autoSaveOfflineOnAdd },
                        set: { val in
                            var copy = manager.preferences
                            copy.autoSaveOfflineOnAdd = val
                            manager.savePreferences(copy)
                        }
                    )) {
                        Label("Save offline copy automatically", systemImage: "arrow.down.doc")
                    }

                    Toggle(isOn: Binding(
                        get: { manager.preferences.suggestCompletionNearEnd },
                        set: { val in
                            var copy = manager.preferences
                            copy.suggestCompletionNearEnd = val
                            manager.savePreferences(copy)
                        }
                    )) {
                        Label("Suggest completion near end", systemImage: "checkmark.circle")
                    }
                } header: {
                    Text("Reading Preferences")
                } footer: {
                    Text("Offline copies let you read saved articles without an internet connection.")
                }

                Section {
                    HStack {
                        Label("Used Storage", systemImage: "internaldrive")
                        Spacer()
                        Text(storageText)
                            .foregroundColor(.secondary)
                    }
                    Button(role: .destructive) {
                        manager.clearAllOfflineCopies()
                    } label: {
                        Label("Clear All Offline Copies", systemImage: "trash")
                    }
                } header: {
                    Text("Offline Storage")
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
#endif
