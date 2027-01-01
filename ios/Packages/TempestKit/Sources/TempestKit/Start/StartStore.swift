import Foundation

/// Where what the user is about to start, and has started, is kept for each
/// Mac. Files on a phone; memory in tests.
public protocol StartStore: Sendable {
    /// Nil when nothing was kept. Throws when it is there and can't be read.
    func read(mac: String) throws -> Data?
    func write(_ data: Data, mac: String) throws
    func delete(mac: String) throws
}

/// One file for each Mac, in no backup. Encrypted until the phone is first
/// unlocked after it starts, and no more strictly: the answer to a start
/// often comes with the phone locked again in a pocket, and must be kept.
public struct StartFiles: StartStore {
    let folder: URL

    public init(folder: URL = .applicationSupportDirectory.appending(path: "Starts")) {
        self.folder = folder
    }

    /// `mac` is a certificate's fingerprint, 64 hex digits.
    private func file(_ mac: String) -> URL { folder.appending(path: "\(mac).json") }

    public func read(mac: String) throws -> Data? {
        do {
            return try Data(contentsOf: file(mac))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func write(_ data: Data, mac: String) throws {
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var folder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        try data.write(
            to: file(mac), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public func delete(mac: String) throws {
        do {
            try FileManager.default.removeItem(at: file(mac))
        } catch CocoaError.fileNoSuchFile {
        }
    }
}
