#if canImport(SwiftUI)
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Management sheet and settings screen for configuring built-in and user-defined search engines.
public struct SearchEngineManagementView: View {
    @Environment(\.presentationMode) private var presentationMode
    public var onUpdate: (() -> Void)?

    @State private var activeEngineID: String = BrowserSearchEngine.duckDuckGo.rawValue
    @State private var customEngines: [CustomSearchEngine] = []
    @State private var isShowingAddSheet: Bool = false
    @State private var editingEngine: CustomSearchEngine? = nil
    @State private var feedbackBanner: String? = nil

    public init(onUpdate: (() -> Void)? = nil) {
        self.onUpdate = onUpdate
    }

    public var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // Built-in Search Engines Card
                        SearchEngineGlassCard(
                            eyebrow: L10n.tr("Built-in"),
                            title: L10n.tr("Built-in Search Engines"),
                            systemImage: "magnifyingglass",
                            tint: .blue
                        ) {
                            ForEach(Array(BrowserSearchEngine.allCases.enumerated()), id: \.element.id) { index, engine in
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle()
                                            .fill(activeEngineID == engine.rawValue ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                            .frame(width: 34, height: 34)
                                        Image(systemName: "magnifyingglass")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(activeEngineID == engine.rawValue ? .accentColor : .secondary)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(engine.displayName)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.primary)
                                        Text(engine.urlTemplate)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    if activeEngineID == engine.rawValue {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.accentColor)
                                            .font(.body)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectEngine(id: engine.rawValue)
                                }
                                .accessibilityLabel("\(engine.displayName), built-in\(activeEngineID == engine.rawValue ? ", selected" : "")")

                                if index < BrowserSearchEngine.allCases.count - 1 {
                                    Divider().opacity(0.5).padding(.leading, 46)
                                }
                            }

                            Text(L10n.tr("Built-in search engines cannot be deleted or renamed."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.top, 2)
                        }

                        // Custom Search Engines Card
                        SearchEngineGlassCard(
                            eyebrow: L10n.tr("Custom"),
                            title: L10n.tr("Custom Search Engines"),
                            systemImage: "sparkles.magnifyingglass",
                            tint: .purple
                        ) {
                            if customEngines.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(L10n.tr("No Custom Search Engines"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text(L10n.tr("Tap '+' to add search engines like Kagi, Ecosia, GitHub, or Wikipedia."))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 4)
                            } else {
                                ForEach(Array(customEngines.enumerated()), id: \.element.id) { index, engine in
                                    HStack(spacing: 12) {
                                        ZStack {
                                            Circle()
                                                .fill(activeEngineID == engine.id ? Color.accentColor.opacity(0.16) : Color.purple.opacity(0.12))
                                                .frame(width: 34, height: 34)
                                            Text(String(engine.name.prefix(1)).uppercased())
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(activeEngineID == engine.id ? .accentColor : .purple)
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(engine.name)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundColor(.primary)
                                                if let desc = engine.searchDescription, !desc.isEmpty {
                                                    Text("• \(desc)")
                                                        .font(.caption)
                                                        .foregroundColor(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Text(engine.urlTemplate)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }

                                        Spacer()

                                        if activeEngineID == engine.id {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundColor(.accentColor)
                                                .font(.body)
                                        }

                                        Button {
                                            editingEngine = engine
                                            isShowingAddSheet = true
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.secondary)
                                                .frame(width: 30, height: 30)
                                                .background(Color.primary.opacity(0.06), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Edit \(engine.name)")

                                        Button(role: .destructive) {
                                            deleteCustomEngines(at: IndexSet(integer: index))
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.red)
                                                .frame(width: 30, height: 30)
                                                .background(Color.red.opacity(0.10), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Delete \(engine.name)")
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selectEngine(id: engine.id)
                                    }
                                    .accessibilityLabel("\(engine.name), custom\(activeEngineID == engine.id ? ", selected" : "")")

                                    if index < customEngines.count - 1 {
                                        Divider().opacity(0.5).padding(.leading, 46)
                                    }
                                }
                            }

                            Text(L10n.tr("Add search engines using URL templates with '%s' as the query placeholder."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }

                if let feedback = feedbackBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text(feedback)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                        Button {
                            feedbackBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .liquidGlassCapsule()
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle(L10n.tr("Search Engines"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if canImport(UIKit)
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        editingEngine = nil
                        isShowingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Custom Search Engine")
                }
                #else
                ToolbarItem {
                    Button(L10n.tr("Done")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem {
                    Button {
                        editingEngine = nil
                        isShowingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
                #endif
            }
            .sheet(isPresented: $isShowingAddSheet) {
                AddOrEditSearchEngineSheet(
                    editingEngine: editingEngine,
                    onSave: { savedEngine in
                        saveCustomEngine(savedEngine)
                    }
                )
            }
            .onAppear {
                loadSettings()
            }
        }
    }

    private func loadSettings() {
        let settings = AppSettings.load()
        self.activeEngineID = settings.activeSearchEngineID
        self.customEngines = settings.customSearchEngines
    }

    private func selectEngine(id: String) {
        self.activeEngineID = id
        var settings = AppSettings.load()
        settings.activeSearchEngineID = id
        if let builtIn = BrowserSearchEngine(rawValue: id) {
            settings.browserSearchEngine = builtIn
        }
        settings.save()
        onUpdate?()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            feedbackBanner = "Selected search engine: \(settings.effectiveActiveSearchEngineName)"
        }
    }

    private func deleteCustomEngines(at offsets: IndexSet) {
        var settings = AppSettings.load()
        var updated = customEngines
        let deletedIDs = offsets.map { updated[$0].id }
        updated.remove(atOffsets: offsets)
        self.customEngines = updated
        settings.customSearchEngines = updated

        // If the active engine was deleted, fallback safely to DuckDuckGo
        if deletedIDs.contains(settings.activeSearchEngineID) {
            settings.activeSearchEngineID = BrowserSearchEngine.duckDuckGo.rawValue
            settings.browserSearchEngine = .duckDuckGo
            self.activeEngineID = BrowserSearchEngine.duckDuckGo.rawValue
        }

        settings.save()
        onUpdate?()
    }

    private func saveCustomEngine(_ engine: CustomSearchEngine) {
        var settings = AppSettings.load()
        var updated = settings.customSearchEngines
        if let idx = updated.firstIndex(where: { $0.id == engine.id }) {
            updated[idx] = engine
        } else {
            updated.append(engine)
        }
        settings.customSearchEngines = updated
        settings.save()
        self.customEngines = updated
        onUpdate?()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            feedbackBanner = "Saved '\(engine.name)'"
        }
    }
}

/// Sheet for adding a new custom search engine or modifying an existing one.
public struct AddOrEditSearchEngineSheet: View {
    @Environment(\.presentationMode) private var presentationMode

    public let editingEngine: CustomSearchEngine?
    public let onSave: (CustomSearchEngine) -> Void

    @State private var name: String = ""
    @State private var urlTemplate: String = ""
    @State private var searchDescription: String = ""
    @State private var validationError: String? = nil

    public init(
        editingEngine: CustomSearchEngine? = nil,
        onSave: @escaping (CustomSearchEngine) -> Void
    ) {
        self.editingEngine = editingEngine
        self.onSave = onSave
        _name = State(initialValue: editingEngine?.name ?? "")
        _urlTemplate = State(initialValue: editingEngine?.urlTemplate ?? "")
        _searchDescription = State(initialValue: editingEngine?.searchDescription ?? "")
    }

    private var isValid: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        switch SearchURLBuilder.validateTemplate(urlTemplate) {
        case .success:
            return true
        case .failure:
            return false
        }
    }

    public var body: some View {
        NavigationView {
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        if let error = validationError {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.red)
                                Text(error)
                                    .font(.caption)
                                    .foregroundColor(.red)
                                Spacer()
                            }
                            .padding(14)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color.red.opacity(0.24), lineWidth: 0.75)
                            )
                        }

                        // Engine Details Card
                        SearchEngineGlassCard(
                            eyebrow: L10n.tr("Details"),
                            title: L10n.tr("Engine Details"),
                            systemImage: "magnifyingglass.circle.fill",
                            tint: .blue
                        ) {
                            TextField(L10n.tr("Engine Name (e.g. Kagi)"), text: $name)
                                .font(.subheadline)
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            TextField(L10n.tr("URL Template (https://...%s)"), text: $urlTemplate)
                                .font(.subheadline)
                                #if canImport(UIKit)
                                .keyboardType(.URL)
                                .autocapitalization(.none)
                                #endif
                                .disableAutocorrection(true)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            TextField(L10n.tr("Description (optional)"), text: $searchDescription)
                                .font(.subheadline)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            Text(L10n.tr("The URL template must begin with 'https://' and contain '%s' where the search terms will be inserted."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        // Template Examples Card
                        SearchEngineGlassCard(
                            eyebrow: L10n.tr("Examples"),
                            title: L10n.tr("Template Examples"),
                            systemImage: "sparkles",
                            tint: .purple
                        ) {
                            exampleRow(name: "Kagi Search:", template: "https://kagi.com/search?q=%s") {
                                if urlTemplate.isEmpty {
                                    name = "Kagi"
                                    urlTemplate = "https://kagi.com/search?q=%s"
                                }
                            }
                            Divider().opacity(0.5)
                            exampleRow(name: "Ecosia:", template: "https://www.ecosia.org/search?q=%s") {
                                if urlTemplate.isEmpty {
                                    name = "Ecosia"
                                    urlTemplate = "https://www.ecosia.org/search?q=%s"
                                }
                            }
                            Divider().opacity(0.5)
                            exampleRow(name: "GitHub Code / Repositories:", template: "https://github.com/search?q=%s") {
                                if urlTemplate.isEmpty {
                                    name = "GitHub"
                                    urlTemplate = "https://github.com/search?q=%s"
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(editingEngine == nil ? "Add Search Engine" : "Edit Search Engine")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if canImport(UIKit)
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(L10n.tr("Cancel")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        save()
                    } label: {
                        Text(L10n.tr("Save"))
                            .font(.body.weight(.bold))
                    }
                    .disabled(!isValid)
                }
                #else
                ToolbarItem {
                    Button(L10n.tr("Cancel")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem {
                    Button(L10n.tr("Save")) {
                        save()
                    }
                    .disabled(!isValid)
                }
                #endif
            }
        }
    }

    private func exampleRow(name: String, template: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.tr(name))
                .font(.caption.weight(.semibold))
                .foregroundColor(.primary)
            Text(template)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTemplate = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDesc = searchDescription.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedName.isEmpty else {
            validationError = "Engine name cannot be empty."
            return
        }

        switch SearchURLBuilder.validateTemplate(trimmedTemplate) {
        case .failure(let err):
            validationError = err.localizedDescription
            return
        case .success:
            break
        }

        let id = editingEngine?.id ?? UUID().uuidString
        let engine = CustomSearchEngine(
            id: id,
            name: trimmedName,
            urlTemplate: trimmedTemplate,
            searchDescription: trimmedDesc.isEmpty ? nil : trimmedDesc
        )
        onSave(engine)
        presentationMode.wrappedValue.dismiss()
    }
}

private struct SearchEngineGlassCard<Content: View>: View {
    let eyebrow: String
    let title: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: systemImage)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                    Text(eyebrow.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(tint)
                }
                Text(title)
                    .font(.headline)
                    .foregroundColor(.primary)
            }

            VStack(alignment: .leading, spacing: 12) {
                content()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: shape)
        .overlay(
            shape
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
    }
}
#endif
