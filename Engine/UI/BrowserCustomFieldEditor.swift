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
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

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
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .modifier(CustomFieldGlassCardModifier())
                    .padding(.horizontal, 24)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, field in
                                HStack(spacing: 12) {
                                    ZStack {
                                        Circle()
                                            .fill((field.isSensitive ? Color.orange : Color.accentColor).opacity(0.14))
                                            .frame(width: 34, height: 34)
                                        Image(systemName: field.isSensitive ? "lock.fill" : "text.alignleft")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(field.isSensitive ? .orange : .accentColor)
                                    }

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
                                                    .background(Color.primary.opacity(0.08), in: Capsule())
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
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.accentColor)
                                            .frame(width: 30, height: 30)
                                            .background(Color.accentColor.opacity(0.12), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Edit \(field.displayName)")

                                    Button(role: .destructive) {
                                        manager.deleteCustomField(id: field.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.red)
                                            .frame(width: 30, height: 30)
                                            .background(Color.red.opacity(0.10), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Delete \(field.displayName)")
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    editingField = field
                                }

                                if index < items.count - 1 {
                                    Divider().opacity(0.5).padding(.leading, 60)
                                }
                            }
                        }
                        .modifier(CustomFieldGlassCardModifier())
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Custom Fields")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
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
            ZStack {
                FilesGlassBackdrop()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // Field Information Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text("FIELD INFORMATION")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.accentColor)

                            VStack(alignment: .leading, spacing: 5) {
                                Text("Field Name")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                TextField("e.g. Student ID", text: $displayName)
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                Text("Value")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                HStack(spacing: 8) {
                                    Group {
                                        if isSensitive && !isValueRevealed {
                                            SecureField("Enter value", text: $value)
                                        } else {
                                            TextField("Enter value", text: $value)
                                        }
                                    }
                                    .font(.subheadline)

                                    if isSensitive {
                                        Button {
                                            isValueRevealed.toggle()
                                        } label: {
                                            Image(systemName: isValueRevealed ? "eye.slash" : "eye")
                                                .font(.caption.weight(.semibold))
                                                .foregroundColor(.secondary)
                                                .frame(width: 30, height: 30)
                                                .background(Color.primary.opacity(0.06), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(isValueRevealed ? "Hide value" : "Reveal value")
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, isSensitive ? 6 : 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            Divider().opacity(0.5)

                            HStack {
                                Text("Category")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Picker("Category", selection: $category) {
                                    ForEach(BrowserFormCategory.allCases) { cat in
                                        Text(cat.rawValue).tag(cat)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }

                            Divider().opacity(0.5)

                            HStack {
                                Text("Field Type")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Picker("Field Type", selection: $fieldType) {
                                    ForEach(BrowserFormFieldKind.allCases) { kind in
                                        Text(kind.rawValue.capitalized).tag(kind)
                                    }
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                            }
                        }
                        .padding(16)
                        .modifier(CustomFieldGlassCardModifier())

                        // Privacy Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text("PRIVACY")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.orange)

                            Toggle(isOn: $isSensitive) {
                                Label("Sensitive Field (Keychain)", systemImage: "lock.fill")
                                    .font(.subheadline.weight(.medium))
                            }

                            Text("Sensitive values are masked by default and protected with Keychain and biometric authentication.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(16)
                        .modifier(CustomFieldGlassCardModifier())

                        // AutoFill Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text("AUTOFILL")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.green)

                            Toggle(isOn: $isAutofillEnabled) {
                                Label("Enable for AutoFill", systemImage: "checkmark.shield")
                                    .font(.subheadline.weight(.medium))
                            }

                            Text("When turned off, this field stays saved but won't be suggested during form scans.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(16)
                        .modifier(CustomFieldGlassCardModifier())

                        // Save Button
                        Button {
                            saveField()
                        } label: {
                            Text(existing == nil ? "Save Custom Field" : "Save Changes")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(canSave ? Color.accentColor : Color.accentColor.opacity(0.45), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSave)

                        if let existing {
                            Button(role: .destructive) {
                                manager.deleteCustomField(id: existing.id)
                                dismiss()
                            } label: {
                                Label("Delete Custom Field", systemImage: "trash")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.red)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.red.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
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

private struct CustomFieldGlassCardModifier: ViewModifier {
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
