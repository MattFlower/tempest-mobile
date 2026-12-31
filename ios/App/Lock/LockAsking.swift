import LocalAuthentication
import TempestKit

/// Asking the system who is there: Face ID or Touch ID, whichever the
/// device has, with the passcode as the way round.
enum LockAsking {
    static func ask(_ reason: String) async -> AppLock.Answer {
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: reason) ? .passed : .cancelled
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel: return .cancelled
            case .passcodeNotSet: return .noPasscode
            default: return .failed(error.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// What this device asks for first, by name: an iPhone Duo and some
    /// iPads have Touch ID.
    static var name: String {
        let context = LAContext()
        // `biometryType` is known only after asking whether it can be used.
        let usable = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: nil)
        guard usable else { return "Passcode" }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Passcode"
        }
    }

    static var symbol: String {
        switch name {
        case "Face ID": "faceid"
        case "Touch ID": "touchid"
        default: "lock"
        }
    }
}
