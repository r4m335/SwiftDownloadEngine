import Foundation
#if canImport(Security) && !os(Linux)
import Security
#endif

public struct BrowserPasswordGeneratorOptions: Codable, Sendable, Equatable {
    public static let minimumLength = 8
    public static let maximumLength = 64

    public var length: Int
    public var includeUppercase: Bool
    public var includeLowercase: Bool
    public var includeNumbers: Bool
    public var includeSpecialCharacters: Bool
    public var excludeAmbiguousCharacters: Bool
    public var usePassphrase: Bool
    public var passphraseWordCount: Int

    public init(
        length: Int = 16,
        includeUppercase: Bool = true,
        includeLowercase: Bool = true,
        includeNumbers: Bool = true,
        includeSpecialCharacters: Bool = true,
        excludeAmbiguousCharacters: Bool = false,
        usePassphrase: Bool = false,
        passphraseWordCount: Int = 4
    ) {
        self.length = min(Self.maximumLength, max(Self.minimumLength, length))
        self.includeUppercase = includeUppercase
        self.includeLowercase = includeLowercase
        self.includeNumbers = includeNumbers
        self.includeSpecialCharacters = includeSpecialCharacters
        self.excludeAmbiguousCharacters = excludeAmbiguousCharacters
        self.usePassphrase = usePassphrase
        self.passphraseWordCount = min(8, max(3, passphraseWordCount))
    }
}

public enum BrowserPasswordStrength: Int, Codable, Sendable, Comparable {
    case weak = 0
    case fair = 1
    case good = 2
    case strong = 3
    case veryStrong = 4

    public static func < (lhs: BrowserPasswordStrength, rhs: BrowserPasswordStrength) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .weak: return "Weak"
        case .fair: return "Fair"
        case .good: return "Good"
        case .strong: return "Strong"
        case .veryStrong: return "Very Strong"
        }
    }
}

public struct BrowserPasswordStrengthReport: Sendable, Equatable {
    public let strength: BrowserPasswordStrength
    public let entropyBits: Double

    public var label: String { strength.label }
}

/// Cryptographically secure password and passphrase generator backed by
/// Apple's `SecRandomCopyBytes` on Apple platforms.
public enum BrowserPasswordGenerator {
    private static let uppercaseChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let lowercaseChars = Array("abcdefghijklmnopqrstuvwxyz")
    private static let numberChars = Array("0123456789")
    private static let specialChars = Array("!@#$%^&*()-_=+[]{};:,.<>?")
    private static let ambiguousCharacters: Set<Character> = ["0", "O", "o", "1", "l", "I", "|"]

    private static let passphraseWords: [String] = [
        "anchor", "atlas", "aurora", "badge", "beacon", "breeze", "canyon", "cedar",
        "cipher", "cobalt", "comet", "compass", "coral", "crest", "crystal", "delta",
        "ember", "falcon", "fjord", "flint", "forest", "galaxy", "glacier", "granite",
        "harbor", "horizon", "indigo", "island", "jasper", "juniper", "keystone", "lagoon",
        "lantern", "laurel", "lotus", "magnet", "marble", "meadow", "meteor", "mirage",
        "nebula", "nectar", "obsidian", "onyx", "orchid", "osprey", "pacific", "pebble",
        "phoenix", "pioneer", "planet", "prairie", "prism", "quartz", "quiver", "raven",
        "redwood", "ripple", "saffron", "sapphire", "sequoia", "shadow", "signal", "silver",
        "solstice", "sparrow", "spectrum", "spruce", "starlight", "summit", "tempest", "thistle",
        "thunder", "timber", "topaz", "torrent", "trident", "tundra", "umbra", "valley",
        "velvet", "vertex", "voyager", "whisper", "willow", "zephyr"
    ]

    /// Generates a cryptographically secure random password or passphrase.
    public static func generate(options: BrowserPasswordGeneratorOptions = BrowserPasswordGeneratorOptions()) -> String {
        if options.usePassphrase {
            return generatePassphrase(wordCount: options.passphraseWordCount)
        }

        let targetLength = min(
            BrowserPasswordGeneratorOptions.maximumLength,
            max(BrowserPasswordGeneratorOptions.minimumLength, options.length)
        )

        func filter(_ chars: [Character]) -> [Character] {
            guard options.excludeAmbiguousCharacters else { return chars }
            return chars.filter { !ambiguousCharacters.contains($0) }
        }

        var pools: [[Character]] = []
        if options.includeUppercase { pools.append(filter(uppercaseChars)) }
        if options.includeLowercase { pools.append(filter(lowercaseChars)) }
        if options.includeNumbers { pools.append(filter(numberChars)) }
        if options.includeSpecialCharacters { pools.append(filter(specialChars)) }

        // Ensure at least lowercase is available if all classes were toggled off
        if pools.isEmpty {
            pools.append(filter(lowercaseChars))
        }

        let combinedPool = pools.flatMap { $0 }
        var result: [Character] = []
        result.reserveCapacity(targetLength)

        // Guarantee at least one character from each enabled class
        for pool in pools where result.count < targetLength {
            result.append(pool[secureRandomIndex(upperBound: pool.count)])
        }

        while result.count < targetLength {
            result.append(combinedPool[secureRandomIndex(upperBound: combinedPool.count)])
        }

        // Fisher-Yates shuffle with CSPRNG
        for idx in stride(from: result.count - 1, through: 1, by: -1) {
            let swapIndex = secureRandomIndex(upperBound: idx + 1)
            if idx != swapIndex {
                result.swapAt(idx, swapIndex)
            }
        }

        return String(result)
    }

    public static func generatePassphrase(wordCount: Int = 4, separator: String = "-") -> String {
        let count = min(8, max(3, wordCount))
        var words: [String] = []
        words.reserveCapacity(count)
        for _ in 0..<count {
            words.append(passphraseWords[secureRandomIndex(upperBound: passphraseWords.count)])
        }
        return words.joined(separator: separator)
    }

    public static func estimateStrength(_ password: String) -> BrowserPasswordStrengthReport {
        guard !password.isEmpty else {
            return BrowserPasswordStrengthReport(strength: .weak, entropyBits: 0)
        }

        var poolSize = 0
        if password.contains(where: { $0.isUppercase }) { poolSize += 26 }
        if password.contains(where: { $0.isLowercase }) { poolSize += 26 }
        if password.contains(where: { $0.isNumber }) { poolSize += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { poolSize += 26 }
        poolSize = max(poolSize, 10)

        let entropy = Double(password.count) * log2(Double(poolSize))
        let strength: BrowserPasswordStrength
        switch entropy {
        case ..<36: strength = .weak
        case 36..<52: strength = .fair
        case 52..<72: strength = .good
        case 72..<96: strength = .strong
        default: strength = .veryStrong
        }
        return BrowserPasswordStrengthReport(strength: strength, entropyBits: entropy)
    }

    /// Generates a cryptographically secure uniform random integer in `0..<upperBound`
    /// using rejection sampling to eliminate modulo bias.
    static func secureRandomIndex(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        if upperBound == 1 { return 0 }

        let bound = UInt32(upperBound)
        let threshold = UInt32.max - (UInt32.max % bound)

        while true {
            let value = secureRandomUInt32()
            if value < threshold {
                return Int(value % bound)
            }
        }
    }

    private static func secureRandomUInt32() -> UInt32 {
        #if canImport(Security) && !os(Linux)
        var value: UInt32 = 0
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        if status == errSecSuccess {
            return value
        }
        #endif
        var rng = SystemRandomNumberGenerator()
        return rng.next()
    }
}
