import Foundation

public enum BrowserQRContentKind: String, Codable, Sendable, Equatable {
    case websiteURL = "Website URL"
    case email = "Email"
    case phone = "Phone"
    case sms = "SMS"
    case wifi = "Wi-Fi"
    case contact = "Contact"
    case location = "Location"
    case paymentPreview = "Payment QR"
    case plainText = "Plain Text"
    case unsafeRejected = "Blocked Unsafe QR"
}

public struct BrowserQRWiFiConfig: Codable, Sendable, Equatable {
    public let ssid: String
    public let security: String
    public let password: String?
    public let isHidden: Bool
}

public struct BrowserQRContactCard: Codable, Sendable, Equatable {
    public let fullName: String?
    public let phone: String?
    public let email: String?
    public let organization: String?
    public let rawVCard: String
}

public struct BrowserQRPaymentPreview: Codable, Sendable, Equatable {
    public let scheme: String
    public let payeeAddress: String?
    public let payeeName: String?
    public let amount: String?
    public let currency: String?
}

public struct BrowserQRParsedResult: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let rawPayload: String
    public let kind: BrowserQRContentKind
    public let url: URL?
    public let displayDomain: String?
    public let wifi: BrowserQRWiFiConfig?
    public let contact: BrowserQRContactCard?
    public let payment: BrowserQRPaymentPreview?
    public let rejectionReason: String?

    public init(
        id: UUID = UUID(),
        rawPayload: String,
        kind: BrowserQRContentKind,
        url: URL? = nil,
        displayDomain: String? = nil,
        wifi: BrowserQRWiFiConfig? = nil,
        contact: BrowserQRContactCard? = nil,
        payment: BrowserQRPaymentPreview? = nil,
        rejectionReason: String? = nil
    ) {
        self.id = id
        self.rawPayload = rawPayload
        self.kind = kind
        self.url = url
        self.displayDomain = displayDomain
        self.wifi = wifi
        self.contact = contact
        self.payment = payment
        self.rejectionReason = rejectionReason
    }

    /// Safe history summary that never exposes Wi-Fi passwords or payment secrets.
    public var redactedHistoryPreview: String {
        switch kind {
        case .wifi:
            return "Wi-Fi: \(wifi?.ssid ?? "Network")"
        case .paymentPreview:
            let payee = payment?.payeeName ?? payment?.payeeAddress ?? "Payment"
            return "Payment QR: \(payee)"
        case .contact:
            return contact?.fullName ?? "Contact Card"
        case .unsafeRejected:
            return "Blocked unsafe QR"
        default:
            return String(rawPayload.prefix(160))
        }
    }
}

/// Parses and validates QR payloads, rejecting dangerous schemes (`javascript:`, `file:`, `data:`, etc.).
public enum BrowserQRContentParser {
    private static let dangerousSchemes: Set<String> = [
        "javascript", "file", "data", "vbscript", "blob"
    ]

    public static func parse(_ rawPayload: String) -> BrowserQRParsedResult {
        let trimmed = rawPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return BrowserQRParsedResult(
                rawPayload: rawPayload,
                kind: .unsafeRejected,
                rejectionReason: "The QR code contains no readable data."
            )
        }

        // 1. Wi-Fi configuration (WIFI:T:WPA;S:SSID;P:PASS;H:false;;)
        if trimmed.uppercased().hasPrefix("WIFI:") {
            if let wifi = parseWiFi(trimmed) {
                return BrowserQRParsedResult(
                    rawPayload: trimmed,
                    kind: .wifi,
                    wifi: wifi
                )
            }
        }

        // 2. Contact card (vCard)
        if trimmed.uppercased().hasPrefix("BEGIN:VCARD") {
            let contact = parseVCard(trimmed)
            return BrowserQRParsedResult(
                rawPayload: trimmed,
                kind: .contact,
                contact: contact
            )
        }

        // 3. Reject dangerous schemes before URL(string:) (characters like '<' or spaces can make URL(string:) nil)
        let lowerTrimmed = trimmed.lowercased()
        for scheme in dangerousSchemes where lowerTrimmed.hasPrefix("\(scheme):") {
            return BrowserQRParsedResult(
                rawPayload: trimmed,
                kind: .unsafeRejected,
                rejectionReason: "Blocked unsafe URL scheme '\(scheme):'."
            )
        }

        // 4. URI / URL / Scheme inspection
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
            if dangerousSchemes.contains(scheme) {
                return BrowserQRParsedResult(
                    rawPayload: trimmed,
                    kind: .unsafeRejected,
                    rejectionReason: "Blocked unsafe URL scheme '\(scheme):'."
                )
            }

            switch scheme {
            case "http", "https":
                guard BrowserURLResolver.isValidWebNavigationURL(url),
                      let host = url.host, !host.isEmpty else {
                    return BrowserQRParsedResult(
                        rawPayload: trimmed,
                        kind: .unsafeRejected,
                        rejectionReason: "The scanned web URL is malformed."
                    )
                }
                return BrowserQRParsedResult(
                    rawPayload: trimmed,
                    kind: .websiteURL,
                    url: url,
                    displayDomain: host.lowercased()
                )

            case "mailto":
                return BrowserQRParsedResult(rawPayload: trimmed, kind: .email, url: url)

            case "tel":
                return BrowserQRParsedResult(rawPayload: trimmed, kind: .phone, url: url)

            case "sms", "smsto":
                return BrowserQRParsedResult(rawPayload: trimmed, kind: .sms, url: url)

            case "geo":
                return BrowserQRParsedResult(rawPayload: trimmed, kind: .location, url: url)

            case "upi":
                let payment = parseUPI(url)
                return BrowserQRParsedResult(
                    rawPayload: trimmed,
                    kind: .paymentPreview,
                    url: nil,
                    payment: payment
                )

            default:
                // Unknown schemes are treated as plain text rather than auto-launched
                return BrowserQRParsedResult(rawPayload: trimmed, kind: .plainText)
            }
        }

        // 4. Plain text fallback
        return BrowserQRParsedResult(rawPayload: trimmed, kind: .plainText)
    }

    private static func parseWiFi(_ raw: String) -> BrowserQRWiFiConfig? {
        let body = String(raw.dropFirst(5))
        var fields: [String: String] = [:]
        var currentKey = ""
        var currentVal = ""
        var readingKey = true
        var escaped = false

        for ch in body {
            if escaped {
                currentVal.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if readingKey {
                if ch == ":" {
                    readingKey = false
                } else if ch != ";" {
                    currentKey.append(ch)
                }
            } else {
                if ch == ";" {
                    if !currentKey.isEmpty {
                        fields[currentKey.uppercased()] = currentVal
                    }
                    currentKey = ""
                    currentVal = ""
                    readingKey = true
                } else {
                    currentVal.append(ch)
                }
            }
        }

        guard let ssid = fields["S"], !ssid.isEmpty else { return nil }
        let security = fields["T"] ?? "nopass"
        let password = fields["P"]
        let hidden = (fields["H"]?.lowercased() == "true")
        return BrowserQRWiFiConfig(ssid: ssid, security: security, password: password, isHidden: hidden)
    }

    private static func parseVCard(_ raw: String) -> BrowserQRContactCard {
        var fullName: String?
        var phone: String?
        var email: String?
        var org: String?

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let upper = trimmed.uppercased()
            if upper.hasPrefix("FN:") {
                fullName = String(trimmed.dropFirst(3))
            } else if upper.hasPrefix("ORG:") {
                org = String(trimmed.dropFirst(4))
            } else if upper.hasPrefix("TEL"), let colon = trimmed.firstIndex(of: ":") {
                phone = phone ?? String(trimmed[trimmed.index(after: colon)...])
            } else if upper.hasPrefix("EMAIL"), let colon = trimmed.firstIndex(of: ":") {
                email = email ?? String(trimmed[trimmed.index(after: colon)...])
            }
        }

        return BrowserQRContactCard(
            fullName: fullName,
            phone: phone,
            email: email,
            organization: org,
            rawVCard: raw
        )
    }

    private static func parseUPI(_ url: URL) -> BrowserQRPaymentPreview {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var dict: [String: String] = [:]
        for item in items {
            if let value = item.value {
                dict[item.name.lowercased()] = value
            }
        }
        return BrowserQRPaymentPreview(
            scheme: "UPI",
            payeeAddress: dict["pa"],
            payeeName: dict["pn"],
            amount: dict["am"],
            currency: dict["cu"] ?? "INR"
        )
    }
}
