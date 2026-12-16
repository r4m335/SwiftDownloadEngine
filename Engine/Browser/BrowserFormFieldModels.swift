import Foundation

public enum BrowserFormCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case personal = "Personal Information"
    case contact = "Contact Information"
    case address = "Address Information"
    case education = "Education Information"
    case professional = "Professional Information"
    case other = "Other Common Fields"
    case custom = "Custom Fields"

    public var id: String { rawValue }
}

public enum BrowserFormFieldKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case text
    case email
    case tel
    case number
    case date
    case url
    case textarea
    case select
    case checkbox
    case radio

    public var id: String { rawValue }
}

public enum BrowserBuiltInFieldKey: String, Codable, CaseIterable, Identifiable, Sendable {
    // Personal Information
    case firstName
    case middleName
    case lastName
    case fullName
    case dateOfBirth
    case gender
    case nationality
    case occupation
    case preferredLanguage

    // Contact Information
    case emailAddress
    case phoneNumber
    case alternatePhone
    case countryCode

    // Address Information
    case addressLine1
    case addressLine2
    case city
    case state
    case pinCode
    case country
    case district

    // Education Information
    case highestQualification
    case institution
    case university
    case course
    case specialization
    case graduationYear
    case registrationNumber

    // Professional Information
    case currentJobTitle
    case company
    case experience
    case skills
    case linkedInURL
    case portfolioURL
    case websiteURL

    // Other Common Fields (Sensitive / Optional)
    case fathersName
    case mothersName
    case emergencyContact
    case passportNumber
    case drivingLicenceNumber
    case panNumber
    case aadhaarNumber

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .firstName: return "First Name"
        case .middleName: return "Middle Name"
        case .lastName: return "Last Name"
        case .fullName: return "Full Name"
        case .dateOfBirth: return "Date of Birth"
        case .gender: return "Gender"
        case .nationality: return "Nationality"
        case .occupation: return "Occupation"
        case .preferredLanguage: return "Preferred Language"
        case .emailAddress: return "Email Address"
        case .phoneNumber: return "Phone Number"
        case .alternatePhone: return "Alternate Phone"
        case .countryCode: return "Country Code"
        case .addressLine1: return "Address Line 1"
        case .addressLine2: return "Address Line 2"
        case .city: return "City"
        case .state: return "State"
        case .pinCode: return "PIN Code"
        case .country: return "Country"
        case .district: return "District"
        case .highestQualification: return "Highest Qualification"
        case .institution: return "Institution"
        case .university: return "University"
        case .course: return "Course"
        case .specialization: return "Specialization"
        case .graduationYear: return "Graduation Year"
        case .registrationNumber: return "Registration Number"
        case .currentJobTitle: return "Current Job Title"
        case .company: return "Company"
        case .experience: return "Experience"
        case .skills: return "Skills"
        case .linkedInURL: return "LinkedIn URL"
        case .portfolioURL: return "Portfolio URL"
        case .websiteURL: return "Website URL"
        case .fathersName: return "Father's Name"
        case .mothersName: return "Mother's Name"
        case .emergencyContact: return "Emergency Contact"
        case .passportNumber: return "Passport Number"
        case .drivingLicenceNumber: return "Driving Licence Number"
        case .panNumber: return "PAN Number"
        case .aadhaarNumber: return "Aadhaar Number"
        }
    }

    public var category: BrowserFormCategory {
        switch self {
        case .firstName, .middleName, .lastName, .fullName, .dateOfBirth,
             .gender, .nationality, .occupation, .preferredLanguage:
            return .personal
        case .emailAddress, .phoneNumber, .alternatePhone, .countryCode:
            return .contact
        case .addressLine1, .addressLine2, .city, .state, .pinCode, .country, .district:
            return .address
        case .highestQualification, .institution, .university, .course,
             .specialization, .graduationYear, .registrationNumber:
            return .education
        case .currentJobTitle, .company, .experience, .skills,
             .linkedInURL, .portfolioURL, .websiteURL:
            return .professional
        case .fathersName, .mothersName, .emergencyContact, .passportNumber,
             .drivingLicenceNumber, .panNumber, .aadhaarNumber:
            return .other
        }
    }

    public var fieldType: BrowserFormFieldKind {
        switch self {
        case .emailAddress: return .email
        case .phoneNumber, .alternatePhone, .countryCode, .emergencyContact: return .tel
        case .dateOfBirth: return .date
        case .graduationYear: return .number
        case .linkedInURL, .portfolioURL, .websiteURL: return .url
        case .skills: return .textarea
        default: return .text
        }
    }

    public var isSensitiveByDefault: Bool {
        switch self {
        case .passportNumber, .drivingLicenceNumber, .panNumber, .aadhaarNumber:
            return true
        default:
            return false
        }
    }
}

public struct BrowserFormFieldItem: Identifiable, Codable, Sendable, Equatable, CustomDebugStringConvertible {
    public let id: UUID
    public var builtInKey: BrowserBuiltInFieldKey?
    public var displayName: String
    public var category: BrowserFormCategory
    public var fieldType: BrowserFormFieldKind
    public var value: String
    public var isSensitive: Bool
    public var isAutofillEnabled: Bool
    public var isCustom: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        builtInKey: BrowserBuiltInFieldKey? = nil,
        displayName: String,
        category: BrowserFormCategory,
        fieldType: BrowserFormFieldKind = .text,
        value: String = "",
        isSensitive: Bool = false,
        isAutofillEnabled: Bool = true,
        isCustom: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.builtInKey = builtInKey
        self.displayName = displayName
        self.category = category
        self.fieldType = fieldType
        self.value = value
        self.isSensitive = isSensitive
        self.isAutofillEnabled = isAutofillEnabled
        self.isCustom = isCustom
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var debugDescription: String {
        "BrowserFormFieldItem(id: \(id.uuidString), name: \(displayName), category: \(category.rawValue), value: REDACTED)"
    }

    public static func makeBuiltInDefaults() -> [BrowserFormFieldItem] {
        BrowserBuiltInFieldKey.allCases.map { key in
            BrowserFormFieldItem(
                builtInKey: key,
                displayName: key.displayName,
                category: key.category,
                fieldType: key.fieldType,
                value: "",
                isSensitive: key.isSensitiveByDefault,
                isAutofillEnabled: !key.isSensitiveByDefault,
                isCustom: false
            )
        }
    }
}

public struct BrowserFormProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var fields: [BrowserFormFieldItem]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        fields: [BrowserFormFieldItem] = BrowserFormFieldItem.makeBuiltInDefaults(),
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.fields = fields
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct BrowserFormWebsiteMapping: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var websiteOrigin: String
    public var fieldIdentifier: String
    public var fieldLabel: String
    public var savedFieldID: UUID
    public var lastUsedAt: Date

    public init(
        id: UUID = UUID(),
        websiteOrigin: String,
        fieldIdentifier: String,
        fieldLabel: String,
        savedFieldID: UUID,
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.websiteOrigin = websiteOrigin
        self.fieldIdentifier = fieldIdentifier
        self.fieldLabel = fieldLabel
        self.savedFieldID = savedFieldID
        self.lastUsedAt = lastUsedAt
    }
}
