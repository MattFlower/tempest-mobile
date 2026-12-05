import CryptoKit
import Foundation
import Security
import Synchronization

/// Accepts a TLS server only when the SHA-256 of its leaf certificate's
/// DER equals the pinned fingerprint. Anything else, and any challenge
/// that is not a server-trust one, is cancelled. It never falls back to
/// the system's default handling, which would refuse the daemon's
/// self-signed certificate and must not be what decides.
///
/// It is the session's delegate, so it covers data tasks and
/// `URLSessionWebSocketTask`s alike.
final class PinningDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, Sendable {
    let fingerprint: String
    /// Counts refusals, so a failed request can say "wrong certificate"
    /// rather than "cancelled".
    private let refused = Mutex(0)

    init(fingerprint: String) {
        self.fingerprint = fingerprint
    }

    var refusals: Int { refused.withLock { $0 } }

    func urlSession(
        _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        decide(challenge)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        decide(challenge)
    }

    func decide(
        _ challenge: URLAuthenticationChallenge
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard
            challenge.protectionSpace.authenticationMethod
                == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust,
            Self.leafFingerprint(trust) == fingerprint
        else {
            refused.withLock { $0 += 1 }
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    /// SHA-256 of the leaf certificate's DER, in lowercase hex.
    static func leafFingerprint(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
            let leaf = chain.first
        else { return nil }
        return Hex.string(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
    }
}

extension URLSession {
    /// A session that talks only to the server holding `fingerprint`'s
    /// certificate, over TLS 1.3, with no cookies, cache or stored
    /// credentials.
    static func pinned(to fingerprint: String) -> (URLSession, PinningDelegate) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        let delegate = PinningDelegate(fingerprint: fingerprint)
        return (
            URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil),
            delegate
        )
    }
}
