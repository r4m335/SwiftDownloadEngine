import Foundation

public struct BrowserFormMatchCandidate: Identifiable, Sendable, Equatable {
    public let id: String
    public let detectedField: BrowserDetectedFormField
    public var matchedField: BrowserFormFieldItem?
    public var valueToFill: String
    public var confidence: BrowserFormMatchConfidence
    public var isSelected: Bool

    public init(
        detectedField: BrowserDetectedFormField,
        matchedField: BrowserFormFieldItem?,
        valueToFill: String,
        confidence: BrowserFormMatchConfidence,
        isSelected: Bool
    ) {
        self.id = detectedField.id
        self.detectedField = detectedField
        self.matchedField = matchedField
        self.valueToFill = valueToFill
        self.confidence = confidence
        self.isSelected = isSelected
    }
}

/// Matches detected webpage form fields against website-specific mappings,
/// active profile built-in fields, and user-created custom fields.
public enum BrowserFormFieldMatcher {
    public static func match(
        detectedFields: [BrowserDetectedFormField],
        websiteOrigin: String?,
        profile: BrowserFormProfile,
        customFields: [BrowserFormFieldItem],
        mappings: [BrowserFormWebsiteMapping]
    ) -> [BrowserFormMatchCandidate] {
        let enabledProfileFields = profile.fields.filter { $0.isAutofillEnabled && !$0.value.isEmpty }
        let enabledCustomFields = customFields.filter { $0.isAutofillEnabled && !$0.value.isEmpty }
        let allAvailableFields = enabledProfileFields + enabledCustomFields

        return detectedFields.map { detected in
            // 1. Check website-specific mapping first
            if let origin = websiteOrigin,
               let mapping = mappings.first(where: {
                   $0.websiteOrigin == origin && $0.fieldIdentifier == detected.stableIdentifier
               }),
               let mappedField = allAvailableFields.first(where: { $0.id == mapping.savedFieldID }) {
                return BrowserFormMatchCandidate(
                    detectedField: detected,
                    matchedField: mappedField,
                    valueToFill: mappedField.value,
                    confidence: .mapping,
                    isSelected: !mappedField.isSensitive
                )
            }

            // 2. Semantic built-in classification
            let classification = BrowserFormFieldClassifier.classify(detected)
            if let key = classification.builtInKey,
               let profileMatch = enabledProfileFields.first(where: { $0.builtInKey == key }) {
                let autoSelect = !profileMatch.isSensitive && classification.confidence >= .medium
                return BrowserFormMatchCandidate(
                    detectedField: detected,
                    matchedField: profileMatch,
                    valueToFill: profileMatch.value,
                    confidence: classification.confidence,
                    isSelected: autoSelect
                )
            }

            // 3. Custom field name similarity match (e.g. "Student ID" -> custom "Student ID")
            let labelLower = detected.displayLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let nameLower = (detected.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let exactCustom = enabledCustomFields.first(where: {
                let customName = $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !customName.isEmpty && (customName == labelLower || (!nameLower.isEmpty && customName == nameLower))
            }) {
                return BrowserFormMatchCandidate(
                    detectedField: detected,
                    matchedField: exactCustom,
                    valueToFill: exactCustom.value,
                    confidence: .medium,
                    isSelected: !exactCustom.isSensitive
                )
            }

            if let fuzzyCustom = enabledCustomFields.first(where: {
                let customName = $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return customName.count >= 3 && (labelLower.contains(customName) || customName.contains(labelLower))
            }) {
                return BrowserFormMatchCandidate(
                    detectedField: detected,
                    matchedField: fuzzyCustom,
                    valueToFill: fuzzyCustom.value,
                    confidence: .suggested,
                    isSelected: false
                )
            }

            return BrowserFormMatchCandidate(
                detectedField: detected,
                matchedField: nil,
                valueToFill: "",
                confidence: .none,
                isSelected: false
            )
        }
    }
}
