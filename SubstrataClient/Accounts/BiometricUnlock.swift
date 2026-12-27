import Foundation
import LocalAuthentication

/// Face ID (or Touch ID, or Optic ID) in front of the saved login: with it on, the app asks
/// for your face before logging in with the login saved in the Keychain.
///
/// The check is the device owner's: Face ID first, with the device passcode as the way in
/// when Face ID fails or is locked out after too many tries. Asking for biometrics only meant
/// that a locked-out Face ID counted as "not available", which let the saved login go out
/// with no check at all on the next launch.
enum BiometricUnlock {
    /// The setting's key in UserDefaults. On unless turned off.
    static let settingKey = "unlockWithBiometrics"

    /// The policy asked for: biometrics, falling back to the device passcode.
    private static let policy = LAPolicy.deviceOwnerAuthentication

    /// Whether the setting is on.
    static var isOn: Bool {
        UserDefaults.standard.object(forKey: settingKey) == nil || UserDefaults.standard.bool(forKey: settingKey)
    }

    /// Whether this device can check its owner: Face ID or the like, or at least a passcode.
    /// Stays true while Face ID is locked out, since the passcode still works.
    static var isAvailable: Bool {
        LAContext().canEvaluatePolicy(policy, error: nil)
    }

    /// "Face ID", "Touch ID", "Optic ID", or "Passcode" on a device with none of those set up.
    static var name: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(policy, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    /// The SF Symbol for `name`.
    static var systemImage: String {
        switch name {
        case "Face ID": "faceid"
        case "Touch ID": "touchid"
        case "Optic ID": "opticid"
        default: "lock"
        }
    }

    /// Asks for a face, or the device passcode after failed tries. True if it was you.
    static func unlock(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "Enter Passcode"
        do {
            return try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch {
            return false
        }
    }
}
