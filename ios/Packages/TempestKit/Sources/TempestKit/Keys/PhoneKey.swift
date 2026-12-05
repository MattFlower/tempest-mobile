import CryptoKit
import Foundation
import Security

/// The phone's P-256 key for one paired Mac. It signs pairing and session
/// messages and never leaves the phone.
///
/// On a device this is always a Secure Enclave key. The Simulator and
/// `swift test` have no Secure Enclave, so they use a software key behind
/// the same protocol (`SoftwarePhoneKey`), and only there.
public protocol PhoneKey: Sendable {
    /// The public point, uncompressed (X9.63: `04‖X‖Y`, 65 bytes).
    var publicKeyX963: Data { get }
    /// ECDSA P-256 over SHA-256 of `message`, ASN.1 DER.
    func signature(for message: Data) throws -> Data
}

extension PhoneKey {
    /// The public key as it travels: standard base64 of the X9.63 point.
    public var publicKeyBase64: String { publicKeyX963.base64EncodedString() }
    /// The phone's id for this key, as the daemon works it out too.
    public var phoneId: String { Signing.phoneId(publicKeyX963: publicKeyX963) }
    /// The six check digits both sides show while pairing.
    public var checkDigits: String { Signing.checkDigits(publicKeyBase64: publicKeyBase64) }
}

/// A key made in the Secure Enclave. Its `dataRepresentation` is an
/// opaque blob that only this device's Secure Enclave can use; that blob
/// is what the Keychain keeps.
public struct SecureEnclavePhoneKey: PhoneKey {
    private let key: SecureEnclave.P256.Signing.PrivateKey

    /// A new key. It may be used whenever the phone is unlocked, with no
    /// Face ID asked on each use (PLAN.md, session 5 decisions).
    public static func make() throws -> SecureEnclavePhoneKey {
        var error: Unmanaged<CFError>?
        guard
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error)
        else {
            throw error?.takeRetainedValue() ?? KeyError.secureEnclaveUnavailable
        }
        return SecureEnclavePhoneKey(
            key: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
    }

    public init(dataRepresentation: Data) throws {
        key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation)
    }

    private init(key: SecureEnclave.P256.Signing.PrivateKey) {
        self.key = key
    }

    public var dataRepresentation: Data { key.dataRepresentation }
    public var publicKeyX963: Data { key.publicKey.x963Representation }

    public func signature(for message: Data) throws -> Data {
        try key.signature(for: message).derRepresentation
    }
}

/// A software P-256 key, for the Simulator and tests only.
public struct SoftwarePhoneKey: PhoneKey {
    private let key: P256.Signing.PrivateKey

    public init() {
        key = P256.Signing.PrivateKey()
    }

    public init(rawRepresentation: Data) throws {
        key = try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)
    }

    public var rawRepresentation: Data { key.rawRepresentation }
    public var publicKeyX963: Data { key.publicKey.x963Representation }

    public func signature(for message: Data) throws -> Data {
        try key.signature(for: message).derRepresentation
    }
}

public enum KeyError: Error, Sendable, Equatable {
    case secureEnclaveUnavailable
    case notFound
    case keychain(OSStatus)
}

/// The signed messages and the values both sides work out, exactly as
/// `docs/companion-api.md` ("Encodings") gives them: UTF-8, lines joined
/// by one `\n`, no final newline, from the strings as they travel.
public enum Signing {
    public static func pairMessage(fingerprint: String, code: String, publicKey: String) -> Data {
        Data(
            ["tempest-companion pair v1", fingerprint, code, publicKey].joined(separator: "\n").utf8
        )
    }

    public static func authMessage(fingerprint: String, phoneId: String, challenge: String) -> Data
    {
        Data(
            ["tempest-companion auth v1", fingerprint, phoneId, challenge]
                .joined(separator: "\n").utf8)
    }

    /// The first 16 bytes of SHA-256 of the 65-byte point, in lowercase hex.
    public static func phoneId(publicKeyX963: Data) -> String {
        Hex.string(SHA256.hash(data: publicKeyX963).prefix(16))
    }

    /// SHA-256 of `"tempest-companion check v1\n" + publicKey`, its first
    /// four bytes big-endian, mod 1 000 000, as six digits.
    public static func checkDigits(publicKeyBase64: String) -> String {
        let digest = Array(
            SHA256.hash(data: Data("tempest-companion check v1\n\(publicKeyBase64)".utf8)))
        let number = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let digits = String(number % 1_000_000)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }

    /// Whether `signature` (DER, base64) is the key's over `message`.
    public static func verify(signature: String, message: Data, publicKey: String) -> Bool {
        guard let der = Data(base64Encoded: signature),
            let point = Data(base64Encoded: publicKey),
            let key = try? P256.Signing.PublicKey(x963Representation: point),
            let parsed = try? P256.Signing.ECDSASignature(derRepresentation: der)
        else { return false }
        return key.isValidSignature(parsed, for: message)
    }
}
