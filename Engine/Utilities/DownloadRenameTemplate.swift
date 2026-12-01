import Foundation

/// Metadata used to expand a download rename template such as `{title}-{resolution}-{domain}`.
public struct DownloadRenameContext: Sendable, Equatable {
    public let title: String?
    public let resolution: String?
    public let domain: String?
    public let originalFilename: String?
    public let date: Date

    public init(
        title: String? = nil,
        resolution: String? = nil,
        domain: String? = nil,
        originalFilename: String? = nil,
        date: Date = Date()
    ) {
        self.title = title
        self.resolution = resolution
        self.domain = domain
        self.originalFilename = originalFilename
        self.date = date
    }
}

/// Expands configurable filename templates with placeholders (`{title}`, `{resolution}`, `{domain}`, `{filename}`, `{date}`)
/// and sanitizes the output into a safe filename.
public enum DownloadRenameTemplate {
    public static let defaultTemplate = "{title}-{resolution}-{domain}"

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()

    /// Renders a template string with the provided context, preserving or appending a file extension.
    public static func render(
        template: String,
        context: DownloadRenameContext,
        fallbackExtension: String? = nil
    ) -> String {
        let trimmedTemplate = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeTemplate = trimmedTemplate.isEmpty ? defaultTemplate : trimmedTemplate

        let originalExt = (context.originalFilename as NSString?)?.pathExtension
        let ext: String
        if let fallback = fallbackExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !fallback.isEmpty {
            ext = fallback
        } else if let originalExt, !originalExt.isEmpty {
            ext = originalExt
        } else {
            ext = ""
        }

        let originalBase = ((context.originalFilename ?? "") as NSString).deletingPathExtension
        let resolvedTitle = sanitizedComponent(context.title) ?? sanitizedComponent(originalBase) ?? "download"
        let resolvedResolution = sanitizedComponent(context.resolution) ?? ""
        let resolvedDomain = sanitizedDomain(context.domain) ?? ""
        let resolvedFilename = sanitizedComponent(originalBase) ?? resolvedTitle
        let resolvedDate = dateFormatter.string(from: context.date)

        var rendered = activeTemplate
        let replacements: [(String, String)] = [
            ("{title}", resolvedTitle),
            ("{resolution}", resolvedResolution),
            ("{domain}", resolvedDomain),
            ("{filename}", resolvedFilename),
            ("{date}", resolvedDate)
        ]
        for (token, value) in replacements {
            rendered = rendered.replacingOccurrences(of: token, with: value, options: .caseInsensitive)
        }

        // Collapse duplicate separators introduced when optional tokens (like {resolution}) are empty.
        while rendered.contains("--") {
            rendered = rendered.replacingOccurrences(of: "--", with: "-")
        }
        while rendered.contains("__") {
            rendered = rendered.replacingOccurrences(of: "__", with: "_")
        }
        while rendered.contains("  ") {
            rendered = rendered.replacingOccurrences(of: "  ", with: " ")
        }

        rendered = sanitizeFilenameStem(rendered)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_ ."))

        if rendered.isEmpty {
            rendered = resolvedFilename.isEmpty ? "download" : resolvedFilename
        }

        if !ext.isEmpty && !rendered.lowercased().hasSuffix(".\(ext.lowercased())") {
            rendered += ".\(ext)"
        }
        return rendered
    }

    private static func sanitizedDomain(_ raw: String?) -> String? {
        guard var host = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty else {
            return nil
        }
        if host.lowercased().hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return sanitizeFilenameStem(host)
    }

    private static func sanitizedComponent(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = sanitizeFilenameStem(raw).trimmingCharacters(in: CharacterSet(charactersIn: "-_ ."))
        return clean.isEmpty ? nil : clean
    }

    private static func sanitizeFilenameStem(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let scalars = raw.unicodeScalars.map { forbidden.contains($0) ? Character("_") : Character($0) }
        return String(scalars)
    }
}
