import Foundation

/// Represents an inclusive IPv4 address range in a BitTorrent IP blocklist.
public struct IPFilterRange: Equatable, Sendable {
    public let start: UInt32
    public let end: UInt32

    public init(start: UInt32, end: UInt32) {
        if start <= end {
            self.start = start
            self.end = end
        } else {
            self.start = end
            self.end = start
        }
    }

    public func contains(_ ip: UInt32) -> Bool {
        ip >= start && ip <= end
    }
}

/// Parses eMule/uTorrent `.dat`, PeerGuardian `.p2p`, single IPv4, and CIDR blocklist files
/// for `libtorrent::ip_filter` peer address blocking.
public enum TorrentIPFilterParser: Sendable {
    /// Parses blocklist text into inclusive IPv4 ranges.
    public static func parse(text: String) -> [IPFilterRange] {
        var ranges: [IPFilterRange] = []
        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//") else { return }
            if let range = parseLine(line) {
                ranges.append(range)
            }
        }
        return ranges
    }

    /// Parses a single line in `.dat` (`start - end , level , desc`), `.p2p` (`desc:start-end`), CIDR, or single IPv4 format.
    public static func parseLine(_ line: String) -> IPFilterRange? {
        // 1. eMule / uTorrent .dat format: "001.002.003.004 - 001.002.003.255 , 000 , Description"
        if let commaIndex = line.firstIndex(of: ",") {
            let rangePart = String(line[..<commaIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let dashRange = parseDashRange(rangePart) {
                return dashRange
            }
        }

        // 2. PeerGuardian .p2p format: "Description:1.2.3.4-1.2.3.255"
        if let colonIndex = line.lastIndex(of: ":") {
            let afterColon = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let dashRange = parseDashRange(afterColon) {
                return dashRange
            }
            if let cidrRange = parseCIDR(afterColon) {
                return cidrRange
            }
            if let single = parseIPv4(afterColon) {
                return IPFilterRange(start: single, end: single)
            }
        }

        // 3. Bare dash range: "1.2.3.4 - 1.2.3.255"
        if let dashRange = parseDashRange(line) {
            return dashRange
        }

        // 4. CIDR notation: "1.2.3.0/24"
        if let cidrRange = parseCIDR(line) {
            return cidrRange
        }

        // 5. Bare IPv4: "1.2.3.4"
        if let single = parseIPv4(line) {
            return IPFilterRange(start: single, end: single)
        }

        return nil
    }

    /// Encodes ranges into packed little-endian `(UInt32 start, UInt32 end)` pairs for fast native bridge transfer.
    public static func packRanges(_ ranges: [IPFilterRange]) -> Data {
        var data = Data(capacity: ranges.count * 8)
        for range in ranges {
            var s = range.start.littleEndian
            var e = range.end.littleEndian
            withUnsafeBytes(of: &s) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &e) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Parses an IPv4 dotted-quad string (including zero-padded `.dat` octets like `001.002.003.004`) into a host-order `UInt32`.
    public static func parseIPv4(_ string: String) -> UInt32? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, let octet = UInt32(part), octet <= 255 else {
                return nil
            }
            result = (result << 8) | octet
        }
        return result
    }

    /// Returns `true` if `ipAddress` falls within any of `ranges`.
    public static func isBlocked(ipAddress: String, in ranges: [IPFilterRange]) -> Bool {
        guard let ip = parseIPv4(ipAddress) else { return false }
        return ranges.contains { $0.contains(ip) }
    }

    private static func parseDashRange(_ text: String) -> IPFilterRange? {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let start = parseIPv4(String(parts[0])),
              let end = parseIPv4(String(parts[1])) else {
            return nil
        }
        return IPFilterRange(start: start, end: end)
    }

    private static func parseCIDR(_ text: String) -> IPFilterRange? {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              let base = parseIPv4(String(parts[0])),
              let prefix = Int(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)),
              prefix >= 0, prefix <= 32 else {
            return nil
        }
        let mask: UInt32 = prefix == 0 ? 0 : (~UInt32(0) << (32 - prefix))
        let start = base & mask
        let end = start | ~mask
        return IPFilterRange(start: start, end: end)
    }
}

/// Manages local storage and optional URL refresh of the active BitTorrent IP blocklist file.
public enum TorrentIPFilterStore {
    public static var defaultBlocklistURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("SwiftDownloadEngine", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ipfilter.dat", isDirectory: false)
    }

    /// Loads and parses ranges from the stored blocklist file (or `customURL`).
    public static func loadRanges(from fileURL: URL = defaultBlocklistURL) -> [IPFilterRange] {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8)
                ?? (try? String(contentsOf: fileURL, encoding: .isoLatin1)) else {
            return []
        }
        return TorrentIPFilterParser.parse(text: content)
    }

    /// Imports a local `.dat` / `.p2p` file into `destinationURL` and returns the parsed ranges.
    @discardableResult
    public static func importBlocklist(from sourceURL: URL, to destinationURL: URL = defaultBlocklistURL) throws -> [IPFilterRange] {
        let data = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let ranges = TorrentIPFilterParser.parse(text: text)
        try data.write(to: destinationURL, options: .atomic)
        return ranges
    }

    /// Downloads a blocklist from `remoteURL`, parses it, saves it atomically to `destinationURL`, and returns the parsed ranges.
    @discardableResult
    public static func refreshBlocklist(from remoteURL: URL, to destinationURL: URL = defaultBlocklistURL) async throws -> [IPFilterRange] {
        let (data, response) = try await URLSession.shared.data(from: remoteURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(
                domain: "TorrentIPFilterStore",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Failed to download blocklist (HTTP \(http.statusCode))."]
            )
        }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let ranges = TorrentIPFilterParser.parse(text: text)
        try data.write(to: destinationURL, options: .atomic)
        return ranges
    }
}
