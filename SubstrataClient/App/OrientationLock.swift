#if os(iOS)
import UIKit

/// Holds the orientations the app allows, which play mode narrows to landscape.
final class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var orientations: UIInterfaceOrientationMask = .all

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Self.orientations
    }
}

@MainActor
enum OrientationLock {
    /// Allows only `mask` (within what Info.plist allows), turning the screen if it must.
    static func set(_ mask: UIInterfaceOrientationMask) {
        guard AppDelegate.orientations != mask else { return }
        AppDelegate.orientations = mask
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        }
    }
}
#endif
