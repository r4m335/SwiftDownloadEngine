import Foundation
import Combine
#if canImport(WebKit)
import WebKit
#endif

@MainActor
public final class BrowserFormAutofillManager: ObservableObject {
    @Published public private(set) var profiles: [BrowserFormProfile] = []
    @Published public var activeProfileID: UUID
    @Published public private(set) var customFields: [BrowserFormFieldItem] = []
    @Published public private(set) var mappings: [BrowserFormWebsiteMapping] = []
    @Published public var matchCandidates: [BrowserFormMatchCandidate] = []
    @Published public private(set) var lastScanOrigin: String?
    @Published public private(set) var isScanning: Bool = false

    private let profileStore: BrowserFormProfileStore
    private let customFieldStore: BrowserCustomFieldStore
    private let mappingStore: BrowserFormMappingStore
    public let passwordManager: BrowserPasswordManager

    public init(
        profileStore: BrowserFormProfileStore = BrowserFormProfileStore(),
        customFieldStore: BrowserCustomFieldStore = BrowserCustomFieldStore(),
        mappingStore: BrowserFormMappingStore = BrowserFormMappingStore(),
        passwordManager: BrowserPasswordManager? = nil
    ) {
        self.profileStore = profileStore
        self.customFieldStore = customFieldStore
        self.mappingStore = mappingStore
        self.passwordManager = passwordManager ?? BrowserPasswordManager()

        let loaded = profileStore.load()
        self.profiles = loaded.profiles
        self.activeProfileID = loaded.activeProfileID
        self.customFields = customFieldStore.load()
        self.mappings = mappingStore.load()
    }

    public var activeProfile: BrowserFormProfile {
        profiles.first(where: { $0.id == activeProfileID }) ?? profiles[0]
    }

    // MARK: - Profile Management

    public func selectProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        activeProfileID = id
        profileStore.save(profiles: profiles, activeProfileID: activeProfileID)
        recomputeMatches()
    }

    @discardableResult
    public func createProfile(name: String) -> BrowserFormProfile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = BrowserFormProfile(name: trimmed.isEmpty ? "New Profile" : trimmed)
        profiles.append(profile)
        activeProfileID = profile.id
        profileStore.save(profiles: profiles, activeProfileID: activeProfileID)
        recomputeMatches()
        return profile
    }

    public func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id {
            activeProfileID = profiles[0].id
        }
        profileStore.save(profiles: profiles, activeProfileID: activeProfileID)
        recomputeMatches()
    }

    public func renameProfile(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = profiles.firstIndex(where: { $0.id == id }) else {
            return
        }
        profiles[index].name = trimmed
        profiles[index].updatedAt = Date()
        profileStore.save(profiles: profiles, activeProfileID: activeProfileID)
    }

    public func updateField(
        _ field: BrowserFormFieldItem,
        inProfile profileID: UUID
    ) {
        guard let pIndex = profiles.firstIndex(where: { $0.id == profileID }),
              let fIndex = profiles[pIndex].fields.firstIndex(where: { $0.id == field.id }) else {
            return
        }
        var updated = field
        updated.updatedAt = Date()
        profiles[pIndex].fields[fIndex] = updated
        profiles[pIndex].updatedAt = Date()
        profileStore.save(profiles: profiles, activeProfileID: activeProfileID)
        recomputeMatches()
    }

    // MARK: - Custom Field Management

    @discardableResult
    public func addCustomField(
        displayName: String,
        value: String,
        category: BrowserFormCategory = .custom,
        fieldType: BrowserFormFieldKind = .text,
        isSensitive: Bool = false,
        isAutofillEnabled: Bool = true
    ) -> BrowserFormFieldItem {
        let item = BrowserFormFieldItem(
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category,
            fieldType: fieldType,
            value: value,
            isSensitive: isSensitive,
            isAutofillEnabled: isAutofillEnabled,
            isCustom: true
        )
        customFields.append(item)
        customFieldStore.save(customFields)
        recomputeMatches()
        return item
    }

    public func updateCustomField(_ field: BrowserFormFieldItem) {
        guard let index = customFields.firstIndex(where: { $0.id == field.id }) else { return }
        var updated = field
        updated.updatedAt = Date()
        customFields[index] = updated
        customFieldStore.save(customFields)
        recomputeMatches()
    }

    public func deleteCustomField(id: UUID) {
        customFields.removeAll { $0.id == id }
        customFieldStore.save(customFields)
        mappings.removeAll { $0.savedFieldID == id }
        mappingStore.save(mappings)
        recomputeMatches()
    }

    public func filteredCustomFields(searchText: String, category: BrowserFormCategory? = nil) -> [BrowserFormFieldItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return customFields.filter { field in
            if let category, field.category != category { return false }
            guard !query.isEmpty else { return true }
            return field.displayName.lowercased().contains(query) ||
                field.category.rawValue.lowercased().contains(query)
        }
    }

    // MARK: - Website-Specific Mappings

    public func saveMapping(
        websiteOrigin: String,
        detectedField: BrowserDetectedFormField,
        savedFieldID: UUID,
        isIncognito: Bool
    ) {
        guard !isIncognito else { return }
        let now = Date()
        if let idx = mappings.firstIndex(where: {
            $0.websiteOrigin == websiteOrigin && $0.fieldIdentifier == detectedField.stableIdentifier
        }) {
            mappings[idx].savedFieldID = savedFieldID
            mappings[idx].fieldLabel = detectedField.displayLabel
            mappings[idx].lastUsedAt = now
        } else {
            mappings.append(BrowserFormWebsiteMapping(
                websiteOrigin: websiteOrigin,
                fieldIdentifier: detectedField.stableIdentifier,
                fieldLabel: detectedField.displayLabel,
                savedFieldID: savedFieldID,
                lastUsedAt: now
            ))
        }
        mappingStore.save(mappings)
        recomputeMatches()
    }

    public func deleteMapping(id: UUID) {
        mappings.removeAll { $0.id == id }
        mappingStore.save(mappings)
        recomputeMatches()
    }

    public func clearMappings(for websiteOrigin: String) {
        mappings.removeAll { $0.websiteOrigin == websiteOrigin }
        mappingStore.save(mappings)
        recomputeMatches()
    }

    public func mappings(for websiteOrigin: String) -> [BrowserFormWebsiteMapping] {
        mappings.filter { $0.websiteOrigin == websiteOrigin }
    }

    // MARK: - Scanning & Filling

    public func applyDetectedFields(_ detected: [BrowserDetectedFormField], websiteURL: URL?) {
        lastScanOrigin = websiteURL.flatMap { BrowserCredentialMatcher.normalizedOrigin(for: $0) }
        matchCandidates = BrowserFormFieldMatcher.match(
            detectedFields: detected,
            websiteOrigin: lastScanOrigin,
            profile: activeProfile,
            customFields: customFields,
            mappings: mappings
        )
    }

    private func recomputeMatches() {
        guard !matchCandidates.isEmpty else { return }
        let detected = matchCandidates.map(\.detectedField)
        matchCandidates = BrowserFormFieldMatcher.match(
            detectedFields: detected,
            websiteOrigin: lastScanOrigin,
            profile: activeProfile,
            customFields: customFields,
            mappings: mappings
        )
    }

    public func selectAllMatches() {
        for idx in matchCandidates.indices {
            if !matchCandidates[idx].valueToFill.isEmpty {
                matchCandidates[idx].isSelected = true
            }
        }
    }

    public func deselectAllMatches() {
        for idx in matchCandidates.indices {
            matchCandidates[idx].isSelected = false
        }
    }

    /// Builds fill instructions for selected candidates, authenticating via Face ID / Touch ID
    /// if any selected field is marked sensitive.
    public func prepareFillInstructions(requireBiometricForSensitive: Bool = true) async -> [BrowserFormFillInstruction]? {
        let selected = matchCandidates.filter { $0.isSelected && !$0.valueToFill.isEmpty }
        guard !selected.isEmpty else { return [] }

        let includesSensitive = selected.contains { $0.matchedField?.isSensitive == true }
        if includesSensitive && requireBiometricForSensitive {
            let ok = await passwordManager.authenticate(reason: "Authenticate to fill sensitive identity fields")
            guard ok else { return nil }
        }

        return selected.map {
            BrowserFormFillInstruction(
                fieldID: $0.detectedField.id,
                value: $0.valueToFill,
                inputType: $0.detectedField.inputType,
                frameIndex: $0.detectedField.frameIndex
            )
        }
    }

    #if canImport(WebKit)
    public func scan(webView: WKWebView) async {
        isScanning = true
        defer { isScanning = false }
        let currentURL = webView.url
        do {
            let result = try await webView.evaluateJavaScript(BrowserFormFieldDetector.scanFormsScript)
            if let json = result as? String {
                let detected = BrowserFormFieldDetector.parseScanResult(json)
                applyDetectedFields(detected, websiteURL: currentURL)
            } else {
                applyDetectedFields([], websiteURL: currentURL)
            }
        } catch {
            applyDetectedFields([], websiteURL: currentURL)
        }
    }

    @discardableResult
    public func fillSelected(in webView: WKWebView) async -> Int {
        guard let instructions = await prepareFillInstructions(), !instructions.isEmpty else {
            return 0
        }
        let script = BrowserFormAutofillBridge.buildFillScript(instructions: instructions)
        guard !script.isEmpty else { return 0 }
        let result = try? await webView.evaluateJavaScript(script)
        return (result as? Int) ?? instructions.count
    }
    #endif
}
