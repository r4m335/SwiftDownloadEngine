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

    private var currentDomain: String {
        guard let origin = manager.lastScanOrigin, !origin.isEmpty else {
            return "Current webpage"
        }
        if let host = URL(string: origin)?.host, !host.isEmpty {
            return host
        }
        return origin
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private var totalDetectedCount: Int {
        manager.matchCandidates.count
    }

    private var matchedCount: Int {
        manager.matchCandidates.filter { $0.matchedField != nil }.count
    }

    private var attentionCount: Int {
        manager.matchCandidates.filter { $0.matchedField == nil || $0.valueToFill.isEmpty }.count
    }

    private var selectedReadyCount: Int {
        manager.matchCandidates.filter { $0.isSelected && !$0.valueToFill.isEmpty }.count
    }

    private var hasAnyFillableValue: Bool {
        manager.matchCandidates.contains { !$0.valueToFill.isEmpty }
    }

    private var groupedBackgroundColor: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    private var cardBackgroundColor: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                if manager.passwordManager.isAppInBackground {
                    hiddenState
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            headerSection

                            if let statusMessage {
                                Label(statusMessage, systemImage: "info.circle")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }

                            if manager.matchCandidates.isEmpty {
                                emptyState
                            } else {
                                detectionSummaryStrip
                                detectedFieldsSection
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 20)
                    }
                    .background(groupedBackgroundColor)

                    bottomActionBar
                }
            }
            .background(groupedBackgroundColor)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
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

    private var hiddenState: some View {
        VStack(spacing: 12) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 40))
                .foregroundColor(.secondary)
            Text("AutoFill Hidden")
                .font(.headline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(groupedBackgroundColor)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AutoFill")
                    .font(.title2.weight(.bold))
                Text(currentDomain)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.title3)
                        .foregroundColor(.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Profile")
                            .font(.caption)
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
                        .labelsHidden()
                    }

                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    Task { await onScan?() }
                } label: {
                    Group {
                        if manager.isScanning {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.body.weight(.semibold))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
                .disabled(manager.isScanning)
                .accessibilityLabel("Rescan page fields")
            }
        }
    }

    private var detectionSummaryStrip: some View {
        HStack(spacing: 8) {
            summaryChip(
                text: "\(totalDetectedCount) \(totalDetectedCount == 1 ? "field" : "fields") detected",
                icon: "doc.text.magnifyingglass",
                tint: .secondary
            )
            summaryChip(
                text: "\(matchedCount) matched",
                icon: "checkmark.circle.fill",
                tint: matchedCount > 0 ? .green : .secondary
            )
            if attentionCount > 0 {
                summaryChip(
                    text: "\(attentionCount) need attention",
                    icon: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            }
        }
    }

    private func summaryChip(text: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundColor(tint)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(cardBackgroundColor, in: Capsule())
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 38))
                .foregroundColor(.secondary)
                .padding(.top, 24)
            Text("No Fillable Fields Detected")
                .font(.headline)
            Text("Open a webpage with a form, or configure your saved profiles and custom fields.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            HStack(spacing: 10) {
                Button("Manage Profiles") { isShowingProfiles = true }
                    .buttonStyle(.bordered)
                Button("Custom Fields") { isShowingCustomFields = true }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
        .background(cardBackgroundColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var detectedFieldsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Detected Fields")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)

            ForEach($manager.matchCandidates) { $candidate in
                BrowserDetectedFieldCard(
                    candidate: $candidate,
                    cardBackground: cardBackgroundColor,
                    onMap: {
                        mappingTargetCandidate = candidate
                    }
                )
            }
        }
    }

    private var bottomActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Button("Select All") {
                    manager.selectAllMatches()
                }
                .buttonStyle(.bordered)
                .disabled(!hasAnyFillableValue)

                Button {
                    Task { @MainActor in
                        let count = await onFillSelected?() ?? 0
                        statusMessage = count > 0 ? "Filled \(count) field(s)" : "No fields filled"
                        if count > 0 { dismiss() }
                    }
                } label: {
                    Text("Fill Selected (\(selectedReadyCount))")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedReadyCount == 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
        }
    }
}

private struct BrowserDetectedFieldCard: View {
    @Binding var candidate: BrowserFormMatchCandidate
    let cardBackground: Color
    let onMap: () -> Void

    private var isUnmatched: Bool {
        candidate.matchedField == nil
    }

    private var isEmptyValue: Bool {
        candidate.valueToFill.isEmpty
    }

    private var isSensitive: Bool {
        candidate.matchedField?.isSensitive == true
    }

    private var borderColor: Color {
        if isUnmatched {
            return .orange.opacity(0.45)
        }
        if candidate.isSelected && !isEmptyValue {
            return .accentColor.opacity(0.45)
        }
        return Color.secondary.opacity(0.14)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Button {
                    candidate.isSelected.toggle()
                } label: {
                    Image(systemName: candidate.isSelected && !isEmptyValue ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(
                            isEmptyValue
                                ? .secondary.opacity(0.45)
                                : (candidate.isSelected ? .accentColor : .secondary)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isEmptyValue)
                .padding(.top, 2)
                .accessibilityLabel(candidate.isSelected ? "Deselect field" : "Select field")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(candidate.detectedField.displayLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(2)

                        Text(candidate.detectedField.inputType.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }

                    if let matched = candidate.matchedField {
                        HStack(spacing: 4) {
                            Image(systemName: isSensitive ? "lock.fill" : "link")
                                .font(.caption2)
                                .foregroundColor(isSensitive ? .orange : .green)
                            Text(matched.displayName)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundColor(.orange)
                            Text("No saved field matched")
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button(action: onMap) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .padding(7)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
                .accessibilityLabel("Change field mapping")
            }

            VStack(alignment: .leading, spacing: 4) {
                if isSensitive {
                    SecureField("Sensitive value", text: $candidate.valueToFill)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline)
                } else {
                    TextField("Enter value to fill", text: $candidate.valueToFill)
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline)
                }

                if isEmptyValue {
                    Text(isUnmatched ? "Map this field or enter a value to enable selection." : "No saved value yet — enter one or choose another field.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(14)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
        .opacity(isEmptyValue ? 0.92 : 1.0)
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
                        mappingRow(for: field, subtitle: field.category.rawValue)
                    }
                }

                if !manager.customFields.isEmpty {
                    Section("Custom Fields") {
                        ForEach(manager.customFields) { field in
                            mappingRow(for: field, subtitle: field.category.rawValue)
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle("Map \"\(candidate.detectedField.displayLabel)\"")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func mappingRow(for field: BrowserFormFieldItem, subtitle: String) -> some View {
        let isCurrent = candidate.matchedField?.id == field.id
        return Button {
            applyMapping(field)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: field.isSensitive ? "lock.fill" : "text.alignleft")
                    .font(.subheadline)
                    .foregroundColor(field.isSensitive ? .orange : .accentColor)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(field.displayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if !field.value.isEmpty {
                    Text(field.isSensitive ? "••••••" : field.value)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Empty")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.vertical, 2)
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
