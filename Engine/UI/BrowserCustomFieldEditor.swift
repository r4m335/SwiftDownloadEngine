#if canImport(SwiftUI)
import SwiftUI

public struct BrowserCustomFieldListView: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedCategory: BrowserFormCategory? = nil
    @State private var editingField: BrowserFormFieldItem? = nil
    @State private var isAddingField: Bool = false

    public init(manager: BrowserFormAutofillManager) {
        self.manager = manager
    }

    public var body: some View {
        let items = manager.filteredCustomFields(searchText: searchText, category: selectedCategory)
        NavigationView {
            List {
                if items.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(searchText.isEmpty ? "No Custom Fields Yet" : "No Matching Custom Fields")
                            .font(.headline)
                        Text("Create custom fields like Student ID, Reference Person, or Application Number.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(items) { field in
                        HStack(spacing: 12) {
                            Image(systemName: field.isSensitive ? "lock.fill" : "text.alignleft")
                                .font(.subheadline)
                                .foregroundColor(field.isSensitive ? .orange : .accentColor)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(field.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    if !field.isAutofillEnabled {
                                        Text("Disabled")
                                            .font(.caption2.weight(.medium))
                                            .foregroundColor(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.14), in: Capsule())
                                    }
                                }
                                Text(field.isSensitive ? "••••••" : (field.value.isEmpty ? "Empty" : field.value))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                editingField = field
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                                    .padding(7)
                                    .background(Color.secondary.opacity(0.12), in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Edit \(field.displayName)")
                        }
                        .padding(.vertical, 2)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            manager.deleteCustomField(id: items[idx].id)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("Custom Fields")
            .searchable(text: $searchText, prompt: "Search custom fields")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isAddingField = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add custom field")
                }
            }
            .sheet(isPresented: $isAddingField) {
                BrowserCustomFieldEditor(manager: manager, existing: nil)
            }
            .sheet(item: $editingField) { field in
                BrowserCustomFieldEditor(manager: manager, existing: field)
            }
        }
    }
}

public struct BrowserCustomFieldEditor: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    let existing: BrowserFormFieldItem?

    @Environment(\.dismiss) private var dismiss
    @State private var displayName: String = ""
    @State private var value: String = ""
    @State private var category: BrowserFormCategory = .custom
    @State private var fieldType: BrowserFormFieldKind = .text
    @State private var isSensitive: Bool = false
    @State private var isAutofillEnabled: Bool = true
    @State private var isValueRevealed: Bool = false

    public init(manager: BrowserFormAutofillManager, existing: BrowserFormFieldItem?) {
        self.manager = manager
        self.existing = existing
    }

    private var canSave: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        NavigationView {
            Form {
                Section("Field Information") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Field Name")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        TextField("e.g. Student ID", text: $displayName)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Value")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack {
                            if isSensitive && !isValueRevealed {
                                SecureField("Enter value", text: $value)
                            } else {
                                TextField("Enter value", text: $value)
                            }
                            if isSensitive {
                                Button {
                                    isValueRevealed.toggle()
                                } label: {
                                    Image(systemName: isValueRevealed ? "eye.slash" : "eye")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(isValueRevealed ? "Hide value" : "Reveal value")
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Picker("Category", selection: $category) {
                        ForEach(BrowserFormCategory.allCases) { cat in
                            Text(cat.rawValue).tag(cat)
                        }
                    }

                    Picker("Field Type", selection: $fieldType) {
                        ForEach(BrowserFormFieldKind.allCases) { kind in
                            Text(kind.rawValue.capitalized).tag(kind)
                        }
                    }
                }

                Section {
                    Toggle(isOn: $isSensitive) {
                        Label("Sensitive Field (Keychain)", systemImage: "lock.fill")
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text("Sensitive values are masked by default and protected with Keychain and biometric authentication.")
                }

                Section {
                    Toggle(isOn: $isAutofillEnabled) {
                        Label("Enable for AutoFill", systemImage: "checkmark.shield")
                    }
                } header: {
                    Text("AutoFill")
                } footer: {
                    Text("When turned off, this field stays saved but won't be suggested during form scans.")
                }

                Section {
                    Button {
                        saveField()
                    } label: {
                        Text(existing == nil ? "Save Custom Field" : "Save Changes")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if let existing {
                    Section {
                        Button(role: .destructive) {
                            manager.deleteCustomField(id: existing.id)
                            dismiss()
                        } label: {
                            Label("Delete Custom Field", systemImage: "trash")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(existing == nil ? "New Custom Field" : "Edit Custom Field")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveField()
                    }
                    .disabled(!canSave)
                }
            }
            .onAppear {
                if let existing {
                    displayName = existing.displayName
                    value = existing.value
                    category = existing.category
                    fieldType = existing.fieldType
                    isSensitive = existing.isSensitive
                    isAutofillEnabled = existing.isAutofillEnabled
                }
            }
        }
    }

    private func saveField() {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        if var existing {
            existing.displayName = trimmedName
            existing.value = value
            existing.category = category
            existing.fieldType = fieldType
            existing.isSensitive = isSensitive
            existing.isAutofillEnabled = isAutofillEnabled
            manager.updateCustomField(existing)
        } else {
            _ = manager.addCustomField(
                displayName: trimmedName,
                value: value,
                category: category,
                fieldType: fieldType,
                isSensitive: isSensitive,
                isAutofillEnabled: isAutofillEnabled
            )
        }
        dismiss()
    }
}
#endif
