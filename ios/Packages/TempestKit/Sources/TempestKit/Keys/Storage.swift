import Foundation
import Security
import Synchronization

/// An address to try for a Mac: an IPv4 literal (from the QR code or
/// Bonjour) and a port.
public struct Endpoint: Codable, Hashable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

/// A Mac this phone is paired with. Identified by its certificate's
/// fingerprint, never by its name or anything Bonjour says.
public struct PairedMac: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { fingerprint }
    public var name: String
    public var fingerprint: String
    /// The addresses from the QR code.
    public var addresses: [String]
    public var port: UInt16
    public var phoneId: String
    /// Names this Mac's key in the key vault.
    public var keyReference: String
    public var pairedAt: UInt64
    /// The address that last answered with the pinned certificate.
    public var lastEndpoint: Endpoint?
    /// When the Mac was last heard from, kept for "last seen" across
    /// launches. Saved when a connection ends, not on every message.
    public var lastSeen: Date?

    public init(
        name: String, fingerprint: String, addresses: [String], port: UInt16, phoneId: String,
        keyReference: String, pairedAt: UInt64, lastEndpoint: Endpoint? = nil
    ) {
        self.name = name
        self.fingerprint = fingerprint
        self.addresses = addresses
        self.port = port
        self.phoneId = phoneId
        self.keyReference = keyReference
        self.pairedAt = pairedAt
        self.lastEndpoint = lastEndpoint
    }

    /// The QR code's addresses, on its port.
    public var pairedEndpoints: [Endpoint] {
        addresses.map { Endpoint(host: $0, port: port) }
    }
}

/// Small secrets by service and account. The Keychain on a phone; memory
/// in tests.
public protocol SecretStore: Sendable {
    func read(service: String, account: String) throws -> Data?
    func write(_ data: Data, service: String, account: String) throws
    func delete(service: String, account: String) throws
    func accounts(service: String) throws -> [String]
}

/// Generic-password items, usable only while the device is unlocked, on
/// this device only: never synced to iCloud, never in a backup
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
public struct KeychainStore: SecretStore {
    public init() {}

    private func base(_ service: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrSynchronizable: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain: kCFBooleanTrue as Any,
        ]
    }

    public func read(service: String, account: String) throws -> Data? {
        var query = base(service)
        query[kSecAttrAccount] = account
        query[kSecReturnData] = kCFBooleanTrue
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeyError.keychain(status) }
        return result as? Data
    }

    public func write(_ data: Data, service: String, account: String) throws {
        var query = base(service)
        query[kSecAttrAccount] = account
        let update: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            query.merge(update) { $1 }
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeyError.keychain(status) }
    }

    public func delete(service: String, account: String) throws {
        var query = base(service)
        query[kSecAttrAccount] = account
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyError.keychain(status)
        }
    }

    public func accounts(service: String) throws -> [String] {
        var query = base(service)
        query[kSecReturnAttributes] = kCFBooleanTrue
        query[kSecMatchLimit] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeyError.keychain(status) }
        let items = result as? [[CFString: Any]] ?? []
        return items.compactMap { $0[kSecAttrAccount] as? String }
    }
}

/// Secrets in memory, for tests.
public final class MemoryStore: SecretStore {
    private let items = Mutex<[String: Data]>([:])

    public init() {}

    public func read(service: String, account: String) throws -> Data? {
        items.withLock { $0["\(service)\n\(account)"] }
    }

    public func write(_ data: Data, service: String, account: String) throws {
        items.withLock { $0["\(service)\n\(account)"] = data }
    }

    public func delete(service: String, account: String) throws {
        _ = items.withLock { $0.removeValue(forKey: "\(service)\n\(account)") }
    }

    public func accounts(service: String) throws -> [String] {
        items.withLock { items in
            items.keys.compactMap { key in
                let parts = key.split(separator: "\n", maxSplits: 1).map(String.init)
                return parts.count == 2 && parts[0] == service ? parts[1] : nil
            }
        }
    }
}

/// Makes, keeps and deletes the phone's keys, one per paired Mac.
public struct KeyVault: Sendable {
    public enum Kind: Sendable {
        /// The only kind a device uses.
        case secureEnclave
        /// The Simulator and tests, which have no Secure Enclave.
        case software
    }

    static let service = "net.gotempest.Mobile.key"
    public let store: any SecretStore
    public let kind: Kind

    public init(store: any SecretStore, kind: Kind) {
        self.store = store
        self.kind = kind
    }

    /// The vault for this build: the Secure Enclave on a device, software
    /// keys in the Simulator.
    public static func forThisDevice(store: any SecretStore = KeychainStore()) -> KeyVault {
        #if targetEnvironment(simulator)
            KeyVault(store: store, kind: .software)
        #else
            KeyVault(store: store, kind: .secureEnclave)
        #endif
    }

    /// A new key, kept under a new reference.
    public func make() throws -> (reference: String, key: any PhoneKey) {
        let reference = UUID().uuidString
        switch kind {
        case .secureEnclave:
            let key = try SecureEnclavePhoneKey.make()
            try store.write(key.dataRepresentation, service: Self.service, account: reference)
            return (reference, key)
        case .software:
            let key = SoftwarePhoneKey()
            try store.write(key.rawRepresentation, service: Self.service, account: reference)
            return (reference, key)
        }
    }

    public func load(_ reference: String) throws -> any PhoneKey {
        guard let data = try store.read(service: Self.service, account: reference) else {
            throw KeyError.notFound
        }
        switch kind {
        case .secureEnclave: return try SecureEnclavePhoneKey(dataRepresentation: data)
        case .software: return try SoftwarePhoneKey(rawRepresentation: data)
        }
    }

    public func delete(_ reference: String) throws {
        try store.delete(service: Self.service, account: reference)
    }
}

/// The paired Macs, one Keychain item each, by fingerprint.
public struct MacStore: Sendable {
    static let service = "net.gotempest.Mobile.mac"
    public let store: any SecretStore
    public let keys: KeyVault

    public init(store: any SecretStore, keys: KeyVault) {
        self.store = store
        self.keys = keys
    }

    public func all() throws -> [PairedMac] {
        try store.accounts(service: Self.service).compactMap { account in
            guard let data = try store.read(service: Self.service, account: account) else {
                return nil
            }
            return try? JSONDecoder().decode(PairedMac.self, from: data)
        }
        .sorted { ($0.name, $0.pairedAt) < ($1.name, $1.pairedAt) }
    }

    /// Keep `mac`. Pairing the same Mac again replaces its record and
    /// deletes the key it had before.
    public func save(_ mac: PairedMac) throws {
        let previous = try store.read(service: Self.service, account: mac.fingerprint)
            .flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
        try store.write(
            try JSONEncoder().encode(mac), service: Self.service, account: mac.fingerprint)
        if let previous, previous.keyReference != mac.keyReference {
            try? keys.delete(previous.keyReference)
        }
    }

    /// Forget `mac` and delete its key.
    public func remove(_ mac: PairedMac) throws {
        try store.delete(service: Self.service, account: mac.fingerprint)
        try keys.delete(mac.keyReference)
    }
}
