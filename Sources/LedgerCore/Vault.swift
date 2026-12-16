import CryptoKit
import Darwin
import Foundation

public enum VaultError: Error, Equatable, LocalizedError {
    case invalidKey, authentication, unsafeLocation, unsupported, tooLarge, changed, empty, selection, writeFailed

    public var errorDescription: String? {
        switch self {
        case .invalidKey: "Enter the complete 44-character recovery key."
        case .authentication: "The recovery key is incorrect or the backup is damaged."
        case .unsafeLocation: "Check local profile permissions and select a separate backup folder. Links are unsupported."
        case .unsupported: "This backup contains unsupported or invalid profile data."
        case .tooLarge: "This backup exceeds the vault size limit. Back up individual ledgers separately."
        case .changed: "The workspace changed during backup. Try again."
        case .empty: "Create a profile before making a backup."
        case .selection: "Select at least one profile in this backup."
        case .writeFailed: "Couldn’t finish writing. Check available space and permissions. Check the profile list before retrying a restore."
        }
    }
}

/// The envelope exposes only a format marker, random nonce, ciphertext and tag.
/// Profile names, entry names and settings are authenticated and encrypted together.
public enum Vault {
    private static let marker = Data("SoloEdgeVault/1\n".utf8)
    static let limit = 256 * 1024 * 1024

    public static func generateKey() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
    }

    private static func decode(_ key: String) throws -> SymmetricKey {
        let text = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bytes = Data(base64Encoded: text), bytes.count == 32, bytes.base64EncodedString() == text else {
            throw VaultError.invalidKey
        }
        return SymmetricKey(data: bytes)
    }

    public static func backup(root: URL, settings: Data, to folder: URL, key: String) throws -> URL {
        let secret = try decode(key)
        let target = try directory(folder, owned: false)
        let local = try directory(root)
        guard local.path != target.path, !target.path.hasPrefix(local.path + "/") else {
            throw VaultError.unsafeLocation
        }
        let start = try changeToken(root: root, settings: settings)
        let snapshot = try capture(root: root, settings: settings)
        guard try changeToken(root: root, settings: settings) == start else { throw VaultError.changed }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plain = try encoder.encode(snapshot)
        guard plain.count <= limit - marker.count - 28 else { throw VaultError.tooLarge }
        let box = try AES.GCM.seal(plain, using: secret, authenticating: marker)
        guard let combined = box.combined else { throw VaultError.writeFailed }
        let data = marker + combined
        let timestamp = Int64(snapshot.created.timeIntervalSince1970 * 1000)
        let url = target.appendingPathComponent("SoloEdge-\(timestamp)-\(UUID().uuidString).soloedgevault")
        // The provider may materialize a placeholder or coordinate a move.
        // No plaintext is staged in the user-selected cloud folder.
        var failure: NSError?
        var result: Result<URL, Error> = .failure(VaultError.writeFailed)
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &failure) { destination in
            result = Result {
                let folder = try directory(destination.deletingLastPathComponent(), owned: false)
                guard folder.path == target.path, destination.lastPathComponent == url.lastPathComponent
                else { throw VaultError.changed }
                let staged = folder.appendingPathComponent(".vault-\(UUID().uuidString)")
                try write(data, to: staged)
                defer { try? FileManager.default.removeItem(at: staged) }
                guard try read(staged, maximum: limit, local: false) == data,
                      renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) == 0 else { throw VaultError.writeFailed }
                return url
            }
        }
        if let failure { throw failure }
        return try result.get()
    }

    public static func open(_ file: URL, key: String) throws -> VaultSnapshot {
        let secret = try decode(key)
        guard try attributes(file).st_mode & S_IFMT == S_IFREG else { throw VaultError.unsafeLocation }
        var failure: NSError?
        var result: Result<Data, Error> = .failure(VaultError.unsafeLocation)
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &failure) { source in
            result = Result { try read(source, maximum: limit, local: false) }
        }
        if let failure { throw failure }
        let data = try result.get()
        guard data.starts(with: marker) else { throw VaultError.unsupported }
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(marker.count))
            plain = try AES.GCM.open(box, using: secret, authenticating: marker)
        } catch { throw VaultError.authentication }
        let payload = try PropertyListDecoder().decode(VaultPayload.self, from: plain)
        try payload.validate()
        return VaultSnapshot(payload: payload)
    }

    public static func snapshots(in folder: URL) throws -> [URL] {
        let url = try directory(folder, owned: false)
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)
        return files.filter { file in
            guard date(file) != nil, let info = try? attributes(file) else { return false }
            return info.st_mode & S_IFMT == S_IFREG
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func date(_ file: URL) -> Date? {
        let name = file.deletingPathExtension().lastPathComponent
        let parts = name.split(separator: "-", maxSplits: 2)
        guard file.pathExtension == "soloedgevault", parts.count == 3, parts[0] == "SoloEdge",
              parts[1].count == 13, let ms = Int64(parts[1]), ms > 0,
              UUID(uuidString: String(parts[2])) != nil else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// Recommend the newest snapshot per distinct UTC day, ISO week and month.
    /// This deliberately never deletes backups, even if clocks differ between Macs.
    public static func retained(_ files: [URL]) -> Set<URL> {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        var keep = Set<URL>()
        let newest = files.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for (component, count) in [(Calendar.Component.day, 30), (.weekOfYear, 12), (.month, 12)] {
            var periods = Set<Date>()
            for file in newest {
                guard let timestamp = date(file), let start = calendar.dateInterval(of: component, for: timestamp)?.start else {
                    keep.insert(file)
                    continue
                }
                if periods.count < count && periods.insert(start).inserted { keep.insert(file) }
            }
        }
        return keep
    }
}

struct VaultPayload: Codable, Sendable {
    let created: Date
    let settings: Data
    let entries: [String: [String: Data]]

    func validate() throws {
        guard !entries.isEmpty else { throw VaultError.empty }
        _ = try PortableSettings.decode(settings)
        guard created.timeIntervalSince1970.isFinite else { throw VaultError.unsupported }
        for (name, items) in entries {
            guard name == LocalProfiles.Profile.original.title || (try? LocalProfiles.name(name)) == name else {
                throw VaultError.unsupported
            }
            for (file, bytes) in items {
                guard Vault.allowed(file) else { throw VaultError.unsupported }
                switch file {
                case "business.json": try BusinessProfile.validate(bytes)
                case "providers.json": try ProviderSettings.validate(bytes)
                default:
                    _ = try LedgerFileStore.previewBackup(bytes)
                }
            }
        }
    }
}

public struct VaultSnapshot: Sendable {
    fileprivate let payload: VaultPayload
    public var settings: Data { payload.settings }
    public var created: Date { payload.created }
    public var profiles: [String] { payload.entries.keys.sorted() }

    /// Publish complete profiles with exclusive renames. Never replace a ledger, even an empty one.
    public func restore(to root: URL, selecting selected: Set<String>? = nil) throws -> [String] {
        let names = selected ?? Set(profiles)
        guard !names.isEmpty, names.isSubset(of: profiles) else { throw VaultError.selection }
        let directory = try Vault.directory(root).appendingPathComponent("Profiles", isDirectory: true)
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw VaultError.writeFailed }
        let parent = try Vault.directory(directory, strict: true)
        var reserved = Set(try FileManager.default.contentsOfDirectory(atPath: parent.path).map { $0.lowercased() })
        var staged = [(URL, URL)]()
        defer {
            for (temporary, _) in staged { try? FileManager.default.removeItem(at: temporary) }
        }
        for name in names.sorted() {
            let base = name == LocalProfiles.Profile.original.title ? "Restored ledger" : name
            var title = base
            if reserved.contains(title.lowercased()) {
                title = "\(String(base.prefix(30))) \(UUID().uuidString.prefix(8))"
                if (try? LocalProfiles.name(title)) == nil { title = "Restored \(UUID().uuidString)" }
            }
            reserved.insert(title.lowercased())
            let stage = parent.appendingPathComponent(".vault-\(UUID().uuidString)", isDirectory: true)
            guard mkdir(stage.path, 0o700) == 0 else { throw VaultError.writeFailed }
            staged.append((stage, parent.appendingPathComponent(title, isDirectory: true)))
            for (filename, bytes) in payload.entries[name] ?? [:] {
                try Vault.write(bytes, to: stage.appendingPathComponent(filename))
            }
        }
        for (stage, target) in staged {
            guard renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 else { throw VaultError.writeFailed }
        }
        return staged.map { $0.1.lastPathComponent }
    }
}
