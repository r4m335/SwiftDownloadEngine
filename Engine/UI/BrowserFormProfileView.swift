#if canImport(SwiftUI)
import SwiftUI

public struct BrowserFormProfileView: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    @Environment(\.dismiss) private var dismiss
    @State private var newProfileName: String = ""
    @State private var isAddingProfile: Bool = false
    @State private var renamingProfile: BrowserFormProfile? = nil
    @State private var renamedProfileName: String = ""
    @State private var searchText: String = ""

    public init(manager: BrowserFormAutofillManager) {
        self.manager = manager
    }

    private var personalFields: [BrowserFormFieldItem] {
        filteredFields(in: [.personal, .contact, .address])
    }

    private var additionalFields: [BrowserFormFieldItem] {
        filteredFields(in: [.education, .professional, .other])
    }

    public var body: some View {
        NavigationView {
            List {
                // Active profile selector at top
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.title2)
                            .foregroundColor(.accentColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Active Profile")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Picker("Active Profile", selection: Binding(
                                get: { manager.activeProfileID },
                                set: { manager.selectProfile($0) }
                            )) {
                                ForEach(manager.profiles) { profile in
                                    Text(profile.name).tag(profile.id)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                    }
                    .padding(.vertical, 2)
                }

                // 1. Profiles management
                Section("Profiles") {
                    ForEach(manager.profiles) { profile in
                        HStack(spacing: 10) {
                            Button {
                                manager.selectProfile(profile.id)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: profile.id == manager.activeProfileID ? "checkmark.circle.fill" : "circle")
                                        .foregroundColor(profile.id == manager.activeProfileID ? .accentColor : .secondary)
                                    Text(profile.name)
                                        .foregroundColor(.primary)
                                }
                            }
                            .buttonStyle(.borderless)

                            Spacer()

                            Button {
                                renamedProfileName = profile.name
                                renamingProfile = profile
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(6)
                                    .background(Color.secondary.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Rename \(profile.name)")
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
                        Label("Add Profile", systemImage: "plus.circle.fill")
                            .foregroundColor(.accentColor)
                    }
                }

                // 2. Personal Information (personal, contact, address)
                if !personalFields.isEmpty {
                    Section("Personal Information") {
                        ForEach(personalFields) { field in
                            BrowserProfileFieldRow(
                                field: field,
                                onSave: { updated in
                                    manager.updateField(updated, inProfile: manager.activeProfileID)
                                }
                            )
                        }
                    }
                }

                // 3. Additional Information (education, professional, other)
                if !additionalFields.isEmpty {
                    Section("Additional Information") {
                        ForEach(additionalFields) { field in
                            BrowserProfileFieldRow(
                                field: field,
                                onSave: { updated in
                                    manager.updateField(updated, inProfile: manager.activeProfileID)
                                }
                            )
                        }
                    }
                }

                // 4. Website Mappings
                if !manager.mappings.isEmpty {
                    Section("Website Mappings") {
                        ForEach(manager.mappings) { mapping in
                            HStack(spacing: 10) {
                                Image(systemName: "link")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mapping.fieldLabel)
                                        .font(.subheadline.weight(.medium))
                                    Text(mapping.websiteOrigin)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 2)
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
                                Label("Clear Mappings for Current Site", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Profiles")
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
            .alert(
                "Rename Profile",
                isPresented: Binding(
                    get: { renamingProfile != nil },
                    set: { if !$0 { renamingProfile = nil } }
                )
            ) {
                TextField("Profile Name", text: $renamedProfileName)
                Button("Save") {
                    if let target = renamingProfile {
                        manager.renameProfile(target.id, to: renamedProfileName)
                    }
                    renamingProfile = nil
                    renamedProfileName = ""
                }
                Button("Cancel", role: .cancel) {
                    renamingProfile = nil
                    renamedProfileName = ""
                }
            }
        }
    }

    private func filteredFields(in categories: [BrowserFormCategory]) -> [BrowserFormFieldItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allowed = Set(categories)
        return manager.activeProfile.fields.filter { field in
            guard allowed.contains(field.category) else { return false }
            guard !query.isEmpty else { return true }
            return field.displayName.lowercased().contains(query) ||
                field.category.rawValue.lowercased().contains(query)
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
            HStack(spacing: 6) {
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
                    #if os(iOS)
                    .scaleEffect(0.85, anchor: .trailing)
                    #endif
                    .accessibilityLabel("Enable AutoFill for \(field.displayName)")
                    .onChange(of: isEnabled) { newVal in
                        var copy = field
                        copy.value = draftValue
                        copy.isAutofillEnabled = newVal
                        onSave(copy)
                    }
            }

            HStack(spacing: 8) {
                if field.isSensitive && !isRevealed {
                    SecureField("Enter \(field.displayName)", text: $draftValue)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline)
                        .onChange(of: draftValue) { newVal in
                            var copy = field
                            copy.value = newVal
                            copy.isAutofillEnabled = isEnabled
                            onSave(copy)
                        }
                } else {
                    TextField("Enter \(field.displayName)", text: $draftValue)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline)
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
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isRevealed ? "Hide value" : "Reveal value")
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            draftValue = field.value
            isEnabled = field.isAutofillEnabled
        }
    }
}
#endif
