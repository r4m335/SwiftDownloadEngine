#if canImport(SwiftUI)
import SwiftUI

public struct BrowserFormProfileView: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    @Environment(\.dismiss) private var dismiss
    @State private var newProfileName: String = ""
    @State private var isAddingProfile: Bool = false
    @State private var searchText: String = ""

    public init(manager: BrowserFormAutofillManager) {
        self.manager = manager
    }

    public var body: some View {
        NavigationView {
            List {
                Section("Profiles") {
                    ForEach(manager.profiles) { profile in
                        HStack {
                            Button {
                                manager.selectProfile(profile.id)
                            } label: {
                                HStack {
                                    Image(systemName: profile.id == manager.activeProfileID ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(profile.id == manager.activeProfileID ? .accentColor : .secondary)
                                    Text(profile.name)
                                        .foregroundColor(.primary)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            manager.deleteProfile(manager.profiles[idx].id)
                        }
                    }

                    Button {
                        isAddingProfile = true
                    } label: {
                        Label("Add Profile", systemImage: "plus.circle")
                    }
                }

                ForEach(BrowserFormCategory.allCases.filter { $0 != .custom }) { category in
                    let fields = filteredFields(in: category)
                    if !fields.isEmpty {
                        Section(category.rawValue) {
                            ForEach(fields) { field in
                                BrowserProfileFieldRow(
                                    field: field,
                                    onSave: { updated in
                                        manager.updateField(updated, inProfile: manager.activeProfileID)
                                    }
                                )
                            }
                        }
                    }
                }

                if !manager.mappings.isEmpty {
                    Section("Website Field Mappings") {
                        ForEach(manager.mappings) { mapping in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mapping.fieldLabel)
                                    .font(.subheadline.weight(.medium))
                                Text(mapping.websiteOrigin)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                manager.deleteMapping(id: manager.mappings[idx].id)
                            }
                        }

                        if let origin = manager.lastScanOrigin,
                           !manager.mappings(for: origin).isEmpty {
                            Button(role: .destructive) {
                                manager.clearMappings(for: origin)
                            } label: {
                                Text("Clear Mappings for Current Site")
                            }
                        }
                    }
                }
            }
            .navigationTitle(manager.activeProfile.name)
            .searchable(text: $searchText, prompt: "Search profile fields")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("New Profile", isPresented: $isAddingProfile) {
                TextField("Profile Name", text: $newProfileName)
                Button("Create") {
                    _ = manager.createProfile(name: newProfileName)
                    newProfileName = ""
                }
                Button("Cancel", role: .cancel) { newProfileName = "" }
            }
        }
    }

    private func filteredFields(in category: BrowserFormCategory) -> [BrowserFormFieldItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return manager.activeProfile.fields.filter { field in
            guard field.category == category else { return false }
            guard !query.isEmpty else { return true }
            return field.displayName.lowercased().contains(query)
        }
    }
}

private struct BrowserProfileFieldRow: View {
    let field: BrowserFormFieldItem
    let onSave: (BrowserFormFieldItem) -> Void

    @State private var draftValue: String = ""
    @State private var isEnabled: Bool = true
    @State private var isRevealed: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(field.displayName)
                    .font(.subheadline.weight(.medium))
                if field.isSensitive {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
                Spacer()
                Toggle("", isOn: $isEnabled)
                    .labelsHidden()
                    .onChange(of: isEnabled) { newVal in
                        var copy = field
                        copy.value = draftValue
                        copy.isAutofillEnabled = newVal
                        onSave(copy)
                    }
            }

            HStack {
                if field.isSensitive && !isRevealed {
                    SecureField("Enter \(field.displayName)", text: $draftValue)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: draftValue) { newVal in
                            var copy = field
                            copy.value = newVal
                            copy.isAutofillEnabled = isEnabled
                            onSave(copy)
                        }
                } else {
                    TextField("Enter \(field.displayName)", text: $draftValue)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: draftValue) { newVal in
                            var copy = field
                            copy.value = newVal
                            copy.isAutofillEnabled = isEnabled
                            onSave(copy)
                        }
                }

                if field.isSensitive {
                    Button {
                        isRevealed.toggle()
                    } label: {
                        Image(systemName: isRevealed ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .padding(.vertical, 2)
        .onAppear {
            draftValue = field.value
            isEnabled = field.isAutofillEnabled
        }
    }
}
#endif
