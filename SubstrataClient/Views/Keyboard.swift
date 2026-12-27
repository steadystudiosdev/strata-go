import SwiftUI

#if os(iOS)
import UIKit

/// How much of the screen the on-screen keyboard covers, from the bottom edge.
///
/// The world view ignores every safe area, the keyboard's included, so the 3D view doesn't
/// shrink when someone types. Its chat panels use this instead to stay above the keyboard.
@MainActor
final class KeyboardHeight: ObservableObject {
    @Published private(set) var height: CGFloat = 0
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                            object: nil, queue: .main) { [weak self] note in
            let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            MainActor.assumeIsolated { self?.update(frame) }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification,
                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(nil) }
        })
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func update(_ frame: CGRect?) {
        var covered: CGFloat = 0
        if let frame, let screen = Self.screenBounds {
            // A floating or undocked iPad keyboard sits above the bottom edge: leave it be.
            let docked = frame.maxY >= screen.maxY - 1
            covered = docked ? max(0, screen.maxY - frame.minY) : 0
        }
        guard covered != height else { return }
        withAnimation(.snappy(duration: 0.25)) { height = covered }
    }

    private static var screenBounds: CGRect? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.bounds }
            .first
    }
}

#endif

#if canImport(UIKit)
import UIKit

/// Puts the keyboard away without sending anything.
@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// A small button beside a text field that puts the keyboard away.
struct HideKeyboardButton: View {
    var body: some View {
        Button {
            dismissKeyboard()
        } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.body)
                .frame(minWidth: 32, minHeight: 32)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Hide Keyboard")
    }
}
#endif

extension View {
    /// Dragging the content down puts the keyboard away (iOS; visionOS has no such option).
    func dismissesKeyboardOnScroll() -> some View {
        #if os(iOS)
        scrollDismissesKeyboard(.interactively)
        #else
        self
        #endif
    }
}
