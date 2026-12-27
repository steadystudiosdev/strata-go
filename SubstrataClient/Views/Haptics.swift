import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Small taps felt through the phone for buttons and things that happen. Nothing elsewhere.
@MainActor
enum Haptics {
    /// A button or control was pressed.
    static func tap() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }

    /// Something bigger: a jump, getting on or off a vehicle.
    static func thump() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    /// A change of state, such as starting to run.
    static func tick() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    static func failure() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}
