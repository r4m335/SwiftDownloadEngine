#if canImport(SwiftUI)
import SwiftUI

/// Routes HTTP/HTTPS links to the in-app browser instead of leaving the app for Safari,
/// while preserving standard system handlers for non-web schemes (such as `mailto:` or `tel:`).
public struct InAppBrowserLink<Label: View>: View {
    public let destination: URL
    private let label: () -> Label

    public init(destination: URL, @ViewBuilder label: @escaping () -> Label) {
        self.destination = destination
        self.label = label
    }

    public static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    public var body: some View {
        if Self.isWebURL(destination) {
            Button {
                NotificationCenter.default.post(
                    name: NSNotification.Name("LIDNavigateBrowserToURL"),
                    object: nil,
                    userInfo: ["url": destination]
                )
            } label: {
                label()
            }
        } else {
            Link(destination: destination, label: label)
        }
    }
}
#endif
