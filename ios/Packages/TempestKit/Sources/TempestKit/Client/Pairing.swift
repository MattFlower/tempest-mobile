import Foundation

/// Pairing with one Mac from a scanned QR code: make a key, show its check
/// digits, `POST /v1/pair`, and keep the Mac once its user allows it.
public struct Pairing: Sendable {
    public let code: PairingCode
    public let keyReference: String
    public let key: any PhoneKey
    private let vault: KeyVault

    /// Makes this pairing's key (in the Secure Enclave on a device).
    public init(code: PairingCode, vault: KeyVault) throws {
        self.code = code
        self.vault = vault
        (keyReference, key) = try vault.make()
    }

    /// The six digits the Mac shows too.
    public var checkDigits: String { key.checkDigits }

    /// Pair, waiting for the Mac's user. On any failure the key is
    /// deleted, since nothing will ever use it.
    public func complete(
        phoneName: String, configuration: ClientConfiguration = ClientConfiguration()
    ) async throws -> PairedMac {
        let client = CompanionClient(
            fingerprint: code.fingerprint,
            endpoints: code.addresses.map { Endpoint(host: $0, port: code.port) },
            key: key, configuration: configuration)
        do {
            try await client.connect()
            if let hello = await client.hello, !hello.supports(.pairing) {
                throw CompanionError.apiNotServed
            }
            let reply = try await client.pair(code: code.code, phoneName: phoneName)
            guard reply.phoneId == key.phoneId else {
                throw CompanionError.badReply("the Mac named another phone id")
            }
            return PairedMac(
                name: code.name, fingerprint: code.fingerprint, addresses: code.addresses,
                port: code.port, phoneId: reply.phoneId, keyReference: keyReference,
                pairedAt: reply.pairedAt, lastEndpoint: await client.endpoint)
        } catch {
            cancel()
            throw error
        }
    }

    /// Give up: delete the key.
    public func cancel() {
        try? vault.delete(keyReference)
    }
}
