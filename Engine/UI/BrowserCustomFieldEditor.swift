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
                        Text(searchText.isEmpty ? "No Custom Fields Yet" : "No Matching Custom Fields")
                            .font(.headline)
                        Text("Create custom fields like Student ID, Reference Person, or Application Number.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    ForEach(items) { field in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(field.displayName)
                                        .font(.headline)
                                    if field.isSensitive {
                                        Image(systemName: "lock.fill")
                                            .font(.caption)
                                            .foregroundColor(.orange)
                                    }
                                    if !field.isAutofillEnabled {
                                        Text("Disabled")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Text(field.isSensitive ? "••••••" : (field.value.isEmpty ? "Empty" : field.value))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button {
                                editingField = field
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            manager.deleteCustomField(id: items[idx].id)
                        }
                    }
                }
            }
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

    public init(manager: BrowserFormAutofillManager, existing: BrowserFormFieldItem?) {
        self.manager = manager
        self.existing = existing
    }

    public var body: some View {
        NavigationView {
            Form {
                Section("Field Details") {
                    TextField("Display Name (e.g. Student ID)", text: $displayName)
                    if isSensitive {
                        SecureField("Value", text: $value)
                    } else {
                        TextField("Value", text: $value)
                    }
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

                Section("Privacy & Behavior") {
                    Toggle("Sensitive Field (Keychain)", isOn: $isSensitive)
                    Toggle("Enable for AutoFill", isOn: $isAutofillEnabled)
                }

                if let existing {
                    Section {
                        Button(role: .destructive) {
                            manager.deleteCustomField(id: existing.id)
                            dismiss()
                        } label: {
                            Text("Delete Custom Field")
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New Custom Field" : "Edit Custom Field")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if var existing {
                            existing.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                            existing.value = value
                            existing.category = category
                            existing.fieldType = fieldType
                            existing.isSensitive = isSensitive
                            existing.isAutofillEnabled = isAutofillEnabled
                            manager.updateCustomField(existing)
                        } else {
                            _ = manager.addCustomField(
                                displayName: displayName,
                                value: value,
                                category: category,
                                fieldType: fieldType,
                                isSensitive: isSensitive,
                                isAutofillEnabled: isAutofillEnabled
                            )
                        }
                        dismiss()
                    }
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
}
#endif
