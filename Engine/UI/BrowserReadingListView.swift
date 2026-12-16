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

    public var body: some View {
        let filtered = manager.filteredItems(
            searchText: searchText,
            filter: selectedFilter,
            collectionID: selectedCollectionID,
            sortOrder: sortOrder
        )

        NavigationView {
            VStack(spacing: 0) {
                filterBar
                collectionBar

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
            .navigationTitle("Reading List")
            .searchable(text: $searchText, prompt: "Search articles, domains, or text")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Picker("Sort By", selection: $sortOrder) {
                            ForEach(ReadingListSortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Sort Reading List")

                    Button {
                        isShowingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Reading List Settings")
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

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([ReadingListFilter.all, .unread, .reading, .completed, .offlineAvailable]) { filter in
                    Button {
                        selectedFilter = filter
                    } label: {
                        Text(filter.rawValue)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selectedFilter == filter ? Color.accentColor : Color.secondary.opacity(0.15))
                            .foregroundColor(selectedFilter == filter ? .white : .primary)
                            .cornerRadius(14)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    private var collectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    selectedCollectionID = nil
                } label: {
                    Text("All Collections")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(selectedCollectionID == nil ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                        .cornerRadius(8)
                }

                ForEach(manager.collections) { col in
                    Button {
                        selectedCollectionID = col.id
                    } label: {
                        Text(col.name)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(selectedCollectionID == col.id ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                            .cornerRadius(8)
                    }
                }

                Button {
                    isCreatingCollection = true
                } label: {
                    Label("New", systemImage: "plus")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1))
                        .cornerRadius(8)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "eyeglasses")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("No Reading List Articles")
                .font(.headline)
            Text("Tap Add to Reading List from the browser menu to save articles for later or offline reading.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 44, height: 44)
                    Image(systemName: item.offlineStatus == .available ? "arrow.down.circle.fill" : "doc.richtext")
                        .foregroundColor(.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.headline)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(item.domain)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let mins = item.estimatedReadingTime {
                            Text("• \(mins) min")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Text("• \(item.status.rawValue)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(statusColor)
                    }
                }

                Spacer()

                Button(action: onShowDetails) {
                    Image(systemName: "info.circle")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
            }

            if item.readingProgress > 0 {
                HStack(spacing: 8) {
                    ProgressView(value: item.readingProgress)
                    Text("\(item.progressPercent)%")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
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
                Label("Details & Collections", systemImage: "folder")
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
                Section("Article") {
                    Text(current.title).font(.headline)
                    Text(current.domain).font(.subheadline).foregroundColor(.secondary)
                    if let desc = current.description, !desc.isEmpty {
                        Text(desc).font(.caption).foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Added")
                        Spacer()
                        Text(current.dateAdded.formatted(date: .abbreviated, time: .shortened))
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Progress")
                        Spacer()
                        Text("\(current.progressPercent)% (\(current.status.rawValue))")
                            .foregroundColor(.secondary)
                    }
                }

                Section("Actions") {
                    Button("Open in Browser", action: onOpenOnline)
                    if let offline = manager.loadOfflineReaderArticle(for: current) {
                        Button("Read Offline Copy") {
                            onOpenOffline(offline)
                        }
                        Button("Remove Offline Copy", role: .destructive) {
                            manager.removeOfflineCopy(for: current.id)
                        }
                    }
                    Button(current.status == .completed ? "Mark as Unread" : "Mark as Completed") {
                        if current.status == .completed {
                            manager.markAsUnread(id: current.id)
                        } else {
                            manager.markAsRead(id: current.id)
                        }
                    }
                    Button("Share Article", action: onShare)
                }

                Section("Collections") {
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
                                Text(col.name)
                                    .foregroundColor(.primary)
                                Spacer()
                                if assigned {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                }

                Section {
                    Button("Remove from Reading List", role: .destructive) {
                        manager.removeArticle(id: current.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Article Details")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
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
                Section("Reading Preferences") {
                    Toggle("Automatically save offline copy", isOn: Binding(
                        get: { manager.preferences.autoSaveOfflineOnAdd },
                        set: { val in
                            var copy = manager.preferences
                            copy.autoSaveOfflineOnAdd = val
                            manager.savePreferences(copy)
                        }
                    ))
                    Toggle("Suggest completion near end", isOn: Binding(
                        get: { manager.preferences.suggestCompletionNearEnd },
                        set: { val in
                            var copy = manager.preferences
                            copy.suggestCompletionNearEnd = val
                            manager.savePreferences(copy)
                        }
                    ))
                }

                Section("Offline Storage") {
                    HStack {
                        Text("Used Storage")
                        Spacer()
                        Text(storageText)
                            .foregroundColor(.secondary)
                    }
                    Button("Clear All Offline Copies", role: .destructive) {
                        manager.clearAllOfflineCopies()
                    }
                }
            }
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
