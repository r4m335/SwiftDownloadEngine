import Foundation

public enum BrowserFormMatchConfidence: String, Codable, Sendable, Equatable, Comparable {
    case mapping
    case high
    case medium
    case suggested
    case none

    private var rank: Int {
        switch self {
        case .mapping: return 4
        case .high: return 3
        case .medium: return 2
        case .suggested: return 1
        case .none: return 0
        }
    }

    public static func < (lhs: BrowserFormMatchConfidence, rhs: BrowserFormMatchConfidence) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct BrowserFormClassification: Sendable, Equatable {
    public let builtInKey: BrowserBuiltInFieldKey?
    public let confidence: BrowserFormMatchConfidence

    public init(builtInKey: BrowserBuiltInFieldKey?, confidence: BrowserFormMatchConfidence) {
        self.builtInKey = builtInKey
        self.confidence = confidence
    }
}

/// Identifies the semantic `BrowserBuiltInFieldKey` of a detected HTML form field
/// using `autocomplete`, `inputType`, `<label>`, `placeholder`, `name`/`id`, and nearby text.
public enum BrowserFormFieldClassifier {

    private static let autocompleteMap: [String: BrowserBuiltInFieldKey] = [
        "given-name": .firstName,
        "additional-name": .middleName,
        "family-name": .lastName,
        "name": .fullName,
        "bday": .dateOfBirth,
        "sex": .gender,
        "language": .preferredLanguage,
        "email": .emailAddress,
        "tel": .phoneNumber,
        "tel-national": .phoneNumber,
        "tel-country-code": .countryCode,
        "street-address": .addressLine1,
        "address-line1": .addressLine1,
        "address-line2": .addressLine2,
        "address-level2": .city,
        "address-level1": .state,
        "postal-code": .pinCode,
        "country": .country,
        "country-name": .country,
        "organization": .company,
        "organization-title": .currentJobTitle,
        "url": .websiteURL
    ]

    public static func classify(_ field: BrowserDetectedFormField) -> BrowserFormClassification {
        // 1. Primary: HTML autocomplete attribute
        if let rawAC = field.autocomplete?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawAC.isEmpty {
            let tokens = rawAC.split(whereSeparator: \.isWhitespace).map(String.init)
            for token in tokens.reversed() {
                if let key = autocompleteMap[token] {
                    return BrowserFormClassification(builtInKey: key, confidence: .high)
                }
            }
        }

        // 2. Input type direct signals (email/tel/url)
        let lowerType = field.inputType.lowercased()
        let combinedSignals = [
            field.label,
            field.placeholder,
            field.name,
            field.elementID,
            field.nearbyText
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .joined(separator: " ")

        if lowerType == "email" {
            return BrowserFormClassification(builtInKey: .emailAddress, confidence: .high)
        }
        if lowerType == "tel" {
            if combinedSignals.contains("alt") || combinedSignals.contains("secondary") {
                return BrowserFormClassification(builtInKey: .alternatePhone, confidence: .medium)
            }
            if combinedSignals.contains("emergency") {
                return BrowserFormClassification(builtInKey: .emergencyContact, confidence: .medium)
            }
            return BrowserFormClassification(builtInKey: .phoneNumber, confidence: .high)
        }

        // 3. Secondary semantic keyword matching across label, placeholder, name, id, nearbyText
        guard !combinedSignals.isEmpty else {
            return BrowserFormClassification(builtInKey: nil, confidence: .none)
        }

        let keywordRules: [(keywords: [String], key: BrowserBuiltInFieldKey)] = [
            (["first name", "given name", "fname", "first_name", "firstname"], .firstName),
            (["middle name", "mname", "middle_name", "middlename"], .middleName),
            (["last name", "surname", "family name", "lname", "last_name", "lastname"], .lastName),
            (["full name", "fullname", "your name", "applicant name"], .fullName),
            (["date of birth", "dob", "birth date", "birthdate", "birthday"], .dateOfBirth),
            (["gender", "sex"], .gender),
            (["nationality", "citizenship"], .nationality),
            (["occupation", "profession"], .occupation),
            (["preferred language", "language"], .preferredLanguage),
            (["e-mail", "email", "mail address"], .emailAddress),
            (["alternate phone", "secondary phone", "alt phone", "alternate mobile"], .alternatePhone),
            (["country code", "dial code", "isd"], .countryCode),
            (["emergency contact", "emergency phone", "emergency number"], .emergencyContact),
            (["phone", "mobile", "contact number", "telephone", "cell"], .phoneNumber),
            (["address line 2", "address2", "addr2", "locality", "apartment", "suite"], .addressLine2),
            (["address line 1", "address1", "addr1", "street", "house name", "mailing address"], .addressLine1),
            (["district"], .district),
            (["city", "town"], .city),
            (["state", "province", "region"], .state),
            (["pin code", "pincode", "postal code", "postcode", "zip", "zipcode"], .pinCode),
            (["country"], .country),
            (["highest qualification", "qualification", "degree"], .highestQualification),
            (["university"], .university),
            (["institution", "college", "school"], .institution),
            (["specialization", "branch", "major", "stream"], .specialization),
            (["graduation year", "passing year", "year of passing", "grad year"], .graduationYear),
            (["registration number", "reg no", "reg_no", "register number", "roll number"], .registrationNumber),
            (["course", "program"], .course),
            (["job title", "designation", "role", "position"], .currentJobTitle),
            (["company", "employer", "organization", "organisation"], .company),
            (["experience", "years of experience"], .experience),
            (["skills", "technical skills"], .skills),
            (["linkedin"], .linkedInURL),
            (["portfolio", "github"], .portfolioURL),
            (["website", "personal site", "homepage"], .websiteURL),
            (["father", "father's name", "fathers name"], .fathersName),
            (["mother", "mother's name", "mothers name"], .mothersName),
            (["passport"], .passportNumber),
            (["driving licence", "driving license", "driver license", "dl number"], .drivingLicenceNumber),
            (["pan number", "pan card", "permanent account"], .panNumber),
            (["aadhaar", "aadhar", "uidai"], .aadhaarNumber)
        ]

        for rule in keywordRules {
            if rule.keywords.contains(where: { combinedSignals.contains($0) }) {
                return BrowserFormClassification(builtInKey: rule.key, confidence: .medium)
            }
        }

        if lowerType == "url" {
            return BrowserFormClassification(builtInKey: .websiteURL, confidence: .suggested)
        }
        if lowerType == "date" {
            return BrowserFormClassification(builtInKey: .dateOfBirth, confidence: .suggested)
        }

        return BrowserFormClassification(builtInKey: nil, confidence: .none)
    }
}
