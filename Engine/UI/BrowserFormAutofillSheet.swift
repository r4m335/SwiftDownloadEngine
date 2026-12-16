#if canImport(SwiftUI)
import SwiftUI

public struct BrowserFormAutofillSheet: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    public let isIncognito: Bool
    public var onScan: (() async -> Void)?
    public var onFillSelected: (() async -> Int)?

    @Environment(\.dismiss) private var dismiss
    @State private var isShowingProfiles: Bool = false
    @State private var isShowingCustomFields: Bool = false
    @State private var mappingTargetCandidate: BrowserFormMatchCandidate?
    @State private var statusMessage: String?

    public init(
        manager: BrowserFormAutofillManager,
        isIncognito: Bool = false,
        onScan: (() async -> Void)? = nil,
        onFillSelected: (() async -> Int)? = nil
    ) {
        self.manager = manager
        self.isIncognito = isIncognito
        self.onScan = onScan
        self.onFillSelected = onFillSelected
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if manager.passwordManager.isAppInBackground {
                    VStack(spacing: 12) {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary)
                        Text("AutoFill Hidden")
                            .font(.headline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    profileBar
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    }
                    if manager.matchCandidates.isEmpty {
                        emptyState
                    } else {
                        detectedFieldsList
                    }
                    bottomActionBar
                }
            }
            .navigationTitle("Form AutoFill")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        isShowingCustomFields = true
                    } label: {
                        Image(systemName: "square.grid.2x2")
                    }
                    .accessibilityLabel("Custom Fields")

                    Button {
                        isShowingProfiles = true
                    } label: {
                        Image(systemName: "person.text.rectangle")
                    }
                    .accessibilityLabel("Profiles")
                }
            }
        }
        .task {
            await onScan?()
        }
        .sheet(isPresented: $isShowingProfiles) {
            BrowserFormProfileView(manager: manager)
        }
        .sheet(isPresented: $isShowingCustomFields) {
            BrowserCustomFieldListView(manager: manager)
        }
        .sheet(item: $mappingTargetCandidate) { candidate in
            BrowserFormFieldMappingPickerSheet(
                manager: manager,
                candidate: candidate,
                isIncognito: isIncognito
            )
        }
    }

    private var profileBar: some View {
        HStack {
            Text("Profile:")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Picker("Profile", selection: Binding(
                get: { manager.activeProfileID },
                set: { manager.selectProfile($0) }
            )) {
                ForEach(manager.profiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .pickerStyle(.menu)
            Spacer()
            Button {
                Task { await onScan?() }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
                    .font(.caption)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("No Fillable Fields Detected")
                .font(.headline)
            Text("Open a webpage with a form, or configure your saved profiles and custom fields.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            HStack(spacing: 12) {
                Button("Manage Profiles") { isShowingProfiles = true }
                    .buttonStyle(.bordered)
                Button("Custom Fields") { isShowingCustomFields = true }
                    .buttonStyle(.bordered)
            }
            Spacer()
        }
    }

    private var detectedFieldsList: some View {
        List {
            ForEach($manager.matchCandidates) { $candidate in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button {
                            candidate.isSelected.toggle()
                        } label: {
                            Image(systemName: candidate.isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(candidate.isSelected ? .accentColor : .secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(candidate.valueToFill.isEmpty)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(candidate.detectedField.displayLabel)
                                .font(.headline)
                            HStack(spacing: 6) {
                                Text(candidate.detectedField.inputType.uppercased())
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.15))
                                    .cornerRadius(4)
                                if let matched = candidate.matchedField {
                                    Text("Matched: \(matched.displayName)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                } else {
                                    Text("No match")
                                        .font(.caption)
                                        .foregroundColor(.orange)
                                }
                            }
                        }

                        Spacer()

                        Button {
                            mappingTargetCandidate = candidate
                        } label: {
                            Text("Map")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                    }

                    if candidate.matchedField?.isSensitive == true {
                        SecureField("Sensitive value", text: $candidate.valueToFill)
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                    } else {
                        TextField("Value to fill (or skip)", text: $candidate.valueToFill)
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            Button("Select All") {
                manager.selectAllMatches()
            }
            .buttonStyle(.bordered)
            .disabled(manager.matchCandidates.allSatisfy { $0.valueToFill.isEmpty })

            Spacer()

            Button {
                Task { @MainActor in
                    manager.selectAllMatches()
                    let count = await onFillSelected?() ?? 0
                    statusMessage = count > 0 ? "Filled \(count) field(s)" : "No fields filled"
                    if count > 0 { dismiss() }
                }
            } label: {
                Text("Fill All")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.bordered)
            .disabled(manager.matchCandidates.allSatisfy { $0.valueToFill.isEmpty })

            Button {
                Task { @MainActor in
                    let count = await onFillSelected?() ?? 0
                    statusMessage = count > 0 ? "Filled \(count) field(s)" : "No fields filled"
                    if count > 0 { dismiss() }
                }
            } label: {
                Text("Fill Selected")
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!manager.matchCandidates.contains { $0.isSelected && !$0.valueToFill.isEmpty })
        }
        .padding()
        .background(.ultraThinMaterial)
    }
}

private struct BrowserFormFieldMappingPickerSheet: View {
    @ObservedObject var manager: BrowserFormAutofillManager
    let candidate: BrowserFormMatchCandidate
    let isIncognito: Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section("Built-in Profile Fields (\(manager.activeProfile.name))") {
                    ForEach(manager.activeProfile.fields) { field in
                        Button {
                            applyMapping(field)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(field.displayName)
                                    Text(field.category.rawValue)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if !field.value.isEmpty {
                                    Text(field.isSensitive ? "••••••" : field.value)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }

                if !manager.customFields.isEmpty {
                    Section("Custom Fields") {
                        ForEach(manager.customFields) { field in
                            Button {
                                applyMapping(field)
                            } label: {
                                HStack {
                                    Text(field.displayName)
                                    Spacer()
                                    Text(field.isSensitive ? "••••••" : field.value)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Map \"\(candidate.detectedField.displayLabel)\"")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func applyMapping(_ field: BrowserFormFieldItem) {
        if let origin = manager.lastScanOrigin {
            manager.saveMapping(
                websiteOrigin: origin,
                detectedField: candidate.detectedField,
                savedFieldID: field.id,
                isIncognito: isIncognito
            )
        }
        if let idx = manager.matchCandidates.firstIndex(where: { $0.id == candidate.id }) {
            manager.matchCandidates[idx].matchedField = field
            manager.matchCandidates[idx].valueToFill = field.value
            manager.matchCandidates[idx].isSelected = !field.value.isEmpty && !field.isSensitive
        }
        dismiss()
    }
}
#endif
