import Foundation
import XCTest
@testable import DownloadEngineKit

final class BrowserFormAutofillTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserFormAutofillTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    // MARK: - Built-in Fields & Sensitive Keychain Isolation

    @MainActor
    func testBuiltInFieldsAndSensitiveValuesNeverPersistInPlaintextJSON() throws {
        let vault = BrowserFormSecretVault(inMemoryOnly: true)
        let profileStore = BrowserFormProfileStore(directoryURL: tempDirectory, secretVault: vault)
        let customStore = BrowserCustomFieldStore(directoryURL: tempDirectory, secretVault: vault)
        let mappingStore = BrowserFormMappingStore(directoryURL: tempDirectory)
        let passwordManager = BrowserPasswordManager(
            store: BrowserCredentialStore(inMemoryOnly: true),
            isBiometricLockEnabled: false
        )

        let manager = BrowserFormAutofillManager(
            profileStore: profileStore,
            customFieldStore: customStore,
            mappingStore: mappingStore,
            passwordManager: passwordManager
        )

        XCTAssertEqual(manager.profiles.count, 3)
        let active = manager.activeProfile
        XCTAssertNotNil(active.fields.first(where: { $0.builtInKey == .firstName }))
        XCTAssertNotNil(active.fields.first(where: { $0.builtInKey == .pinCode }))
        XCTAssertNotNil(active.fields.first(where: { $0.builtInKey == .highestQualification }))

        // Populate a normal field and a sensitive field (Passport Number)
        if var firstName = active.fields.first(where: { $0.builtInKey == .firstName }) {
            firstName.value = "Ramees"
            manager.updateField(firstName, inProfile: active.id)
        }
        if var passport = active.fields.first(where: { $0.builtInKey == .passportNumber }) {
            XCTAssertTrue(passport.isSensitive)
            XCTAssertFalse(passport.isAutofillEnabled)
            passport.value = "P9876543"
            passport.isAutofillEnabled = true
            manager.updateField(passport, inProfile: active.id)
        }

        // Verify plaintext JSON on disk does NOT contain the sensitive passport value
        let jsonData = try Data(contentsOf: tempDirectory.appendingPathComponent("profiles.json"))
        let jsonString = String(data: jsonData, encoding: .utf8) ?? ""
        XCTAssertTrue(jsonString.contains("Ramees"))
        XCTAssertFalse(jsonString.contains("P9876543"))

        // Reloading from store hydrates the sensitive value from Keychain/vault
        let reloaded = BrowserFormProfileStore(directoryURL: tempDirectory, secretVault: vault).load()
        let reloadedPassport = reloaded.profiles.first(where: { $0.id == active.id })?.fields.first(where: { $0.builtInKey == .passportNumber })
        XCTAssertEqual(reloadedPassport?.value, "P9876543")
    }

    // MARK: - Classification & Matching

    func testFieldClassificationSynonymsAndAutocompletePriority() {
        let acField = BrowserDetectedFormField(
            id: "lid-ff-1",
            stableIdentifier: "input|text|ac:given-name",
            tagName: "input",
            inputType: "text",
            autocomplete: "given-name",
            label: "Your Name"
        )
        let acResult = BrowserFormFieldClassifier.classify(acField)
        XCTAssertEqual(acResult.builtInKey, .firstName)
        XCTAssertEqual(acResult.confidence, .high)

        let contactField = BrowserDetectedFormField(
            id: "lid-ff-2",
            stableIdentifier: "input|text|label:contact number",
            tagName: "input",
            inputType: "text",
            label: "Contact Number"
        )
        XCTAssertEqual(BrowserFormFieldClassifier.classify(contactField).builtInKey, .phoneNumber)

        let zipField = BrowserDetectedFormField(
            id: "lid-ff-3",
            stableIdentifier: "input|text|name:zip",
            tagName: "input",
            inputType: "text",
            name: "zip",
            placeholder: "Postal Code"
        )
        XCTAssertEqual(BrowserFormFieldClassifier.classify(zipField).builtInKey, .pinCode)

        let surnameField = BrowserDetectedFormField(
            id: "lid-ff-4",
            stableIdentifier: "input|text|label:surname",
            tagName: "input",
            inputType: "text",
            label: "Surname"
        )
        XCTAssertEqual(BrowserFormFieldClassifier.classify(surnameField).builtInKey, .lastName)
    }

    // MARK: - Custom Fields, Website Mappings, Incognito Isolation & Fill Script

    @MainActor
    func testCustomFieldsWebsiteMappingsIncognitoIsolationAndFillScript() async {
        let vault = BrowserFormSecretVault(inMemoryOnly: true)
        let manager = BrowserFormAutofillManager(
            profileStore: BrowserFormProfileStore(directoryURL: tempDirectory, secretVault: vault),
            customFieldStore: BrowserCustomFieldStore(directoryURL: tempDirectory, secretVault: vault),
            mappingStore: BrowserFormMappingStore(directoryURL: tempDirectory),
            passwordManager: BrowserPasswordManager(
                store: BrowserCredentialStore(inMemoryOnly: true),
                isBiometricLockEnabled: false
            )
        )

        // Allow duplicate-looking custom field names for different contexts
        let app1 = manager.addCustomField(displayName: "Application Number", value: "APP2026")
        let app2 = manager.addCustomField(displayName: "Application Number", value: "UNIV999")
        XCTAssertEqual(manager.customFields.count, 2)
        XCTAssertNotEqual(app1.id, app2.id)

        let unusualDetected = BrowserDetectedFormField(
            id: "lid-ff-1",
            stableIdentifier: "input|text|name:cand_ref_code",
            tagName: "input",
            inputType: "text",
            name: "cand_ref_code",
            label: "Candidate Reference Code"
        )

        let siteURL = URL(string: "https://admissions.university.edu/apply")!
        manager.applyDetectedFields([unusualDetected], websiteURL: siteURL)
        XCTAssertEqual(manager.matchCandidates.first?.confidence, BrowserFormMatchConfidence.none)

        // Incognito must NOT persist mapping
        manager.saveMapping(
            websiteOrigin: "https://admissions.university.edu",
            detectedField: unusualDetected,
            savedFieldID: app1.id,
            isIncognito: true
        )
        XCTAssertTrue(manager.mappings.isEmpty)

        // Normal session persists mapping and future scans match with .mapping confidence
        manager.saveMapping(
            websiteOrigin: "https://admissions.university.edu",
            detectedField: unusualDetected,
            savedFieldID: app1.id,
            isIncognito: false
        )
        manager.applyDetectedFields([unusualDetected], websiteURL: siteURL)
        XCTAssertEqual(manager.matchCandidates.first?.confidence, .mapping)
        XCTAssertEqual(manager.matchCandidates.first?.valueToFill, "APP2026")
        XCTAssertEqual(manager.matchCandidates.first?.isSelected, true)

        // Build fill script: dispatches input/change/blur, never calls form.submit()
        let instructions = await manager.prepareFillInstructions()
        XCTAssertEqual(instructions?.count, 1)
        if let instructions {
            let script = BrowserFormAutofillBridge.buildFillScript(instructions: instructions)
            XCTAssertTrue(script.contains("APP2026"))
            XCTAssertTrue(script.contains("dispatchEvent(new Event('input'"))
            XCTAssertTrue(script.contains("dispatchEvent(new Event('change'"))
            XCTAssertFalse(script.contains(".submit("))
        }
    }
}
