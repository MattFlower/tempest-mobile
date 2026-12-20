import Foundation

/// Why a request to a Mac failed.
public enum CompanionError: Error, Sendable, Equatable {
    /// The daemon answered with an error reply.
    case api(APIError, status: Int)
    /// A server answered, but not with the pinned certificate. It is not
    /// this Mac (or the Mac made a new certificate, and must be paired
    /// again).
    case wrongCertificate
    /// None of the addresses answered.
    case unreachable
    /// The daemon does not serve this build's API version: the app is too
    /// old for it.
    case apiNotServed
    /// A reply that does not decode.
    case badReply(String)
    /// The network failed in some other way.
    case transport(URLError.Code)

    /// The API's error kind, when the daemon gave one.
    public var kind: ErrorKind? {
        if case .api(let error, _) = self { return error.kind.handledAs }
        return nil
    }

    /// Whether no answer came from the daemon at all, so that what was
    /// asked may or may not have been done. An input request that ends
    /// this way can be sent again with the same `requestId`.
    public var isNoAnswer: Bool {
        switch self {
        case .transport, .unreachable, .wrongCertificate, .badReply: true
        case .api, .apiNotServed: false
        }
    }

    /// Any error from a request, as a `CompanionError`.
    public static func from(_ error: any Error) -> CompanionError {
        if let error = error as? CompanionError { return error }
        if let error = error as? URLError { return .transport(error.code) }
        if error is CancellationError { return .transport(.cancelled) }
        return .badReply(String(describing: error))
    }
}

extension CompanionError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .api(let error, _):
            switch error.kind.handledAs {
            case .notPaired:
                "This Mac no longer knows this phone. Remove it here and pair again."
            case .pairingClosed:
                "That pairing code can't be used any more. Show a new QR code on your Mac."
            case .approvalDenied:
                "Pairing was refused on the Mac."
            case .approvalTimeout:
                "Nobody pressed Allow on the Mac in time. Show a new QR code and try again."
            case .tooBusy:
                "The Mac is busy. Try again in a moment."
            case .herdrCoreUnavailable:
                "Tempest's terminals are not running on the Mac."
            case .agentNotFound:
                "This agent is no longer on the Mac."
            case .notAnAgent:
                "This is a terminal, not an agent. Terminals can't be read from the phone yet."
            case .agentNotRunning:
                "This agent has ended."
            case .hostUnreachable:
                "The Mac can't reach the machine this agent runs on."
            default:
                error.message
            }
        case .wrongCertificate:
            "Something answered at this Mac's address, but it isn't the Mac this phone paired with."
        case .unreachable,
            // What `URLError` says of these is a bare number.
            .transport(.cannotConnectToHost), .transport(.cannotFindHost),
            .transport(.networkConnectionLost), .transport(.notConnectedToInternet),
            .transport(.timedOut):
            "Can't reach the Mac. Check that it is awake and on the same network, or on Tailscale."
        case .apiNotServed:
            "This Mac's Tempest no longer speaks to this version of the app. Update the app."
        case .badReply(let detail):
            "The Mac sent a reply this app doesn't understand (\(detail))."
        case .transport(let code):
            URLError(code).localizedDescription
        }
    }
}
