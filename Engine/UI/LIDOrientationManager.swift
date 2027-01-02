import Foundation
#if canImport(UIKit)
import UIKit

/// Centralized manager for application interface orientation lifecycle.
/// Enforces portrait orientation across the app while allowing the full-screen
/// media player to freely rotate and toggles orientations dynamically without reloading media.
@MainActor
public final class LIDOrientationManager: ObservableObject {
    public static let shared = LIDOrientationManager()

    /// Indicates whether the media player is currently active and allowed to rotate.
    public var isPlayerActive: Bool = false

    /// Indicates whether a WKWebView is currently presenting HTML5/element fullscreen video.
    public var isWebFullscreenActive: Bool = false

    /// The active orientation preference applied to the player.
    public private(set) var activeOrientationPreference: LIDPlayerOrientationPreference = .auto

    public init() {}

    #if os(iOS)
    @available(iOS 16.0, *)
    private func notifyOrientationUpdate(in windowScene: UIWindowScene) {
        func notify(_ vc: UIViewController?) {
            guard let vc else { return }
            vc.setNeedsUpdateOfSupportedInterfaceOrientations()
            if let presented = vc.presentedViewController {
                notify(presented)
            }
        }
        for window in windowScene.windows {
            notify(window.rootViewController)
        }
    }

    @available(iOS 16.0, *)
    private func requestGeometry(_ mask: UIInterfaceOrientationMask, in windowScene: UIWindowScene, session: String, label: String) {
        notifyOrientationUpdate(in: windowScene)
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
            PipelineLogger.shared.logPlayer(
                session: session,
                category: "OrientationManager",
                message: "\(label) notice: \(error.localizedDescription)"
            )
        }
    }
    #endif

    /// Restores the app interface to portrait orientation upon player dismissal.
    public func restorePortrait(session: String = "IDLE") {
        self.isPlayerActive = false
        #if os(iOS)
        if #available(iOS 16.0, *) {
            if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                requestGeometry(.portrait, in: windowScene, session: session, label: "requestGeometryUpdate(.portrait)")
            }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        PipelineLogger.shared.logPlayer(
            session: session,
            category: "OrientationManager",
            message: "Restored portrait orientation on player dismissal"
        )
        #endif
    }

    /// Toggles orientation between portrait and landscape during media playback.
    public func toggleOrientation(session: String = "IDLE") {
        self.isPlayerActive = true
        #if os(iOS)
        if #available(iOS 16.0, *) {
            if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                let isLandscape = windowScene.effectiveGeometry.interfaceOrientation.isLandscape || windowScene.interfaceOrientation.isLandscape
                let targetMask: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
                requestGeometry(targetMask, in: windowScene, session: session, label: "toggleOrientation")
            }
        } else {
            let isLandscape = UIDevice.current.orientation.isLandscape
            let targetOrientation = isLandscape ? UIInterfaceOrientation.portrait.rawValue : UIInterfaceOrientation.landscapeRight.rawValue
            UIDevice.current.setValue(targetOrientation, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        PipelineLogger.shared.logPlayer(
            session: session,
            category: "OrientationManager",
            message: "Toggled player orientation"
        )
        #endif
    }

    /// Requests landscape orientation for player launch when preferred.
    public func requestLandscape(session: String = "IDLE") {
        self.isPlayerActive = true
        #if os(iOS)
        if #available(iOS 16.0, *) {
            if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                requestGeometry(.landscapeRight, in: windowScene, session: session, label: "requestLandscape")
            }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.landscapeRight.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        PipelineLogger.shared.logPlayer(
            session: session,
            category: "OrientationManager",
            message: "Requested landscape orientation for player"
        )
        #endif
    }

    /// Requests portrait orientation for player launch when preferred.
    public func requestPortrait(session: String = "IDLE") {
        self.isPlayerActive = true
        #if os(iOS)
        if #available(iOS 16.0, *) {
            if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                requestGeometry(.portrait, in: windowScene, session: session, label: "requestPortrait")
            }
        } else {
            UIDevice.current.setValue(UIInterfaceOrientation.portrait.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
        PipelineLogger.shared.logPlayer(
            session: session,
            category: "OrientationManager",
            message: "Requested portrait orientation for player"
        )
        #endif
    }

    /// Applies the configured orientation policy upon player launch.
    public func applyOrientationPreference(_ preference: LIDPlayerOrientationPreference, session: String = "IDLE") {
        self.isPlayerActive = true
        self.activeOrientationPreference = preference
        switch preference {
        case .auto:
            #if os(iOS)
            if #available(iOS 16.0, *) {
                if let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                    requestGeometry(.allButUpsideDown, in: windowScene, session: session, label: "applyAuto")
                }
            } else {
                UIViewController.attemptRotationToDeviceOrientation()
            }
            #endif
            PipelineLogger.shared.logPlayer(session: session, category: "OrientationManager", message: "Applied auto sensor orientation policy")
        case .landscape:
            requestLandscape(session: session)
        case .portrait:
            requestPortrait(session: session)
        }
    }
}
#else
@MainActor
public final class LIDOrientationManager: ObservableObject {
    public static let shared = LIDOrientationManager()
    public var isPlayerActive: Bool = false
    public var isWebFullscreenActive: Bool = false
    public var activeOrientationPreference: LIDPlayerOrientationPreference = .auto
    public init() {}
    public func restorePortrait(session: String = "IDLE") {}
    public func applyOrientationPreference(_ preference: LIDPlayerOrientationPreference, session: String = "IDLE") {}
    public func toggleOrientation(session: String = "IDLE") {}
}
#endif
