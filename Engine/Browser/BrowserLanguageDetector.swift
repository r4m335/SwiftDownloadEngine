import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

public struct BrowserLanguageSample: Codable, Sendable, Equatable {
    public let htmlLang: String?
    public let metaLanguage: String?
    public let ogLocale: String?
    public let httpContentLanguage: String?
    public let visibleText: String

    public init(
        htmlLang: String? = nil,
        metaLanguage: String? = nil,
        ogLocale: String? = nil,
        httpContentLanguage: String? = nil,
        visibleText: String
    ) {
        self.htmlLang = htmlLang
        self.metaLanguage = metaLanguage
        self.ogLocale = ogLocale
        self.httpContentLanguage = httpContentLanguage
        self.visibleText = visibleText
    }
}

public struct BrowserDetectedLanguage: Sendable, Equatable {
    public let languageCode: String
    public let displayName: String
    public let confidence: Double
    public let shouldPromptTranslation: Bool
    public let isUncertain: Bool

    public var isEnglish: Bool {
        BrowserTranslationPreferences.normalizedLanguageCode(languageCode) == "en"
    }
}

/// Confidence-based webpage language detector.
///
/// Evaluates visible document text alongside HTML `lang`, HTTP `Content-Language`,
/// and Open Graph metadata, normalizing regional variants (e.g. `fr-CA` -> `fr`).
public enum BrowserLanguageDetector {
    public static let minimumReadableCharacters = 40
    public static let minimumPromptConfidence = 0.65

    private static let fallbackNames: [String: String] = [
        "en": "English", "fr": "French", "de": "German", "es": "Spanish",
        "pt": "Portuguese", "it": "Italian", "nl": "Dutch", "ru": "Russian",
        "ar": "Arabic", "hi": "Hindi", "ml": "Malayalam", "ta": "Tamil",
        "te": "Telugu", "kn": "Kannada", "bn": "Bengali", "ja": "Japanese",
        "ko": "Korean", "zh": "Chinese", "tr": "Turkish", "vi": "Vietnamese",
        "th": "Thai", "id": "Indonesian", "pl": "Polish", "uk": "Ukrainian"
    ]

    public static func displayName(for languageCode: String) -> String {
        let norm = BrowserTranslationPreferences.normalizedLanguageCode(languageCode)
        if let localized = Locale(identifier: "en").localizedString(forLanguageCode: norm),
           !localized.isEmpty {
            return localized.capitalized
        }
        return fallbackNames[norm] ?? norm.uppercased()
    }

    public static func detect(from sample: BrowserLanguageSample) -> BrowserDetectedLanguage? {
        let cleanedText = cleanReadableText(sample.visibleText)
        let minChars = containsCompactScript(cleanedText) ? 20 : minimumReadableCharacters
        guard cleanedText.count >= minChars else {
            return nil
        }

        let textDetection = detectTextLanguage(cleanedText)
        let declaredHints = [
            sample.htmlLang,
            sample.httpContentLanguage,
            sample.metaLanguage,
            sample.ogLocale
        ]
        .compactMap { raw -> String? in
            guard let raw else { return nil }
            let first = raw.split(separator: ",").first.map(String.init) ?? raw
            let norm = BrowserTranslationPreferences.normalizedLanguageCode(first)
            return norm.isEmpty || norm == "und" ? nil : norm
        }

        let primaryHint = declaredHints.first

        // Prefer high-confidence text detection (handles websites with wrong/missing <html lang>)
        if let textDet = textDetection {
            if textDet.code == "en" && textDet.confidence >= 0.55 {
                return BrowserDetectedLanguage(
                    languageCode: "en",
                    displayName: "English",
                    confidence: textDet.confidence,
                    shouldPromptTranslation: false,
                    isUncertain: false
                )
            }

            // If text detection matches a non-English language with solid confidence
            if textDet.code != "en" {
                // Boost slightly when HTML/HTTP metadata agrees
                let agreedBoost = (primaryHint == textDet.code) ? 0.1 : 0.0
                let effectiveConfidence = min(1.0, textDet.confidence + agreedBoost)

                // Check for mixed English + non-English uncertainty
                if effectiveConfidence < minimumPromptConfidence {
                    return BrowserDetectedLanguage(
                        languageCode: textDet.code,
                        displayName: displayName(for: textDet.code),
                        confidence: effectiveConfidence,
                        shouldPromptTranslation: false,
                        isUncertain: true
                    )
                }

                return BrowserDetectedLanguage(
                    languageCode: textDet.code,
                    displayName: displayName(for: textDet.code),
                    confidence: effectiveConfidence,
                    shouldPromptTranslation: true,
                    isUncertain: false
                )
            }
        }

        // Fallback to declared metadata only when text detection was inconclusive
        if let hint = primaryHint {
            let isEng = hint == "en"
            return BrowserDetectedLanguage(
                languageCode: hint,
                displayName: displayName(for: hint),
                confidence: isEng ? 0.8 : 0.7,
                shouldPromptTranslation: !isEng,
                isUncertain: false
            )
        }

        return nil
    }

    static func cleanReadableText(_ raw: String) -> String {
        // Strip URLs and collapse whitespace so navigation links/URLs don't skew detection
        let withoutURLs = raw.replacingOccurrences(
            of: #"https?://\S+"#,
            with: " ",
            options: .regularExpression
        )
        let components = withoutURLs.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        return components.joined(separator: " ")
    }

    private static func containsCompactScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) ||
            (0x3040...0x30FF).contains(scalar.value) ||
            (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    private static func detectTextLanguage(_ text: String) -> (code: String, confidence: Double)? {
        #if canImport(NaturalLanguage) && !os(Linux)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        if let best = hypotheses.max(by: { $0.value < $1.value }),
           best.key != .undetermined {
            let code = BrowserTranslationPreferences.normalizedLanguageCode(best.key.rawValue)
            return (code, best.value)
        }
        #endif

        // Cross-platform script & lexical fallback (covers non-Apple test runs as well)
        return fallbackScriptAndLexicalDetect(text)
    }

    private static func fallbackScriptAndLexicalDetect(_ text: String) -> (code: String, confidence: Double)? {
        var totalLetters = 0
        var counts: [String: Int] = [:]

        for scalar in text.unicodeScalars {
            guard CharacterSet.letters.contains(scalar) else { continue }
            totalLetters += 1
            switch scalar.value {
            case 0x0D00...0x0D7F: counts["ml", default: 0] += 1 // Malayalam
            case 0x0900...0x097F: counts["hi", default: 0] += 1 // Devanagari (Hindi)
            case 0x0600...0x06FF: counts["ar", default: 0] += 1 // Arabic
            case 0x3040...0x30FF: counts["ja", default: 0] += 1 // Hiragana / Katakana
            case 0xAC00...0xD7AF: counts["ko", default: 0] += 1 // Hangul
            case 0x4E00...0x9FFF: counts["zh", default: 0] += 1 // CJK
            case 0x0400...0x04FF: counts["ru", default: 0] += 1 // Cyrillic
            default: counts["latin", default: 0] += 1
            }
        }

        guard totalLetters >= 15 else { return nil }
        for (lang, count) in counts where lang != "latin" {
            let ratio = Double(count) / Double(totalLetters)
            if ratio >= 0.35 {
                return (lang, min(0.98, 0.55 + ratio * 0.45))
            }
        }

        let lower = " " + text.lowercased() + " "
        let markers: [(code: String, words: [String])] = [
            ("fr", [" le ", " la ", " les ", " de ", " des ", " est ", " pour ", " avec ", " une ", " dans "]),
            ("de", [" der ", " die ", " das ", " und ", " ist ", " für ", " mit ", " ein ", " eine ", " nicht "]),
            ("es", [" el ", " la ", " los ", " las ", " de ", " que ", " para ", " con ", " una ", " por "]),
            ("en", [" the ", " and ", " is ", " for ", " with ", " that ", " this ", " from ", " are ", " was "])
        ]

        var bestCode: String?
        var bestHits = 0
        var totalHits = 0
        for entry in markers {
            let hits = entry.words.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
            totalHits += hits
            if hits > bestHits {
                bestHits = hits
                bestCode = entry.code
            }
        }

        if let bestCode, bestHits >= 2 {
            let dominance = Double(bestHits) / Double(max(1, totalHits))
            let confidence = min(0.95, 0.55 + dominance * 0.4)
            return (bestCode, confidence)
        }

        return nil
    }
}
