import CryptoKit
import Darwin
import Foundation

extension Vault {
    static func allowed(_ name: String) -> Bool {
        if ["ledger.soloedge.json", "business.json", "providers.json"].contains(name) { return true }
        guard name.hasPrefix("Recovered-"), name.hasSuffix(".soloedge.json") else { return false }
        let id = String(name.dropFirst("Recovered-".count).dropLast(".soloedge.json".count))
        return id.count == 36 && UUID(uuidString: id) != nil
    }

    static func attributes(_ url: URL) throws -> stat {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else { throw VaultError.unsafeLocation }
        return info
    }

    static func directory(_ url: URL, owned: Bool = true, strict: Bool = false) throws -> URL {
        let info = try attributes(url)
        guard info.st_mode & S_IFMT == S_IFDIR else { throw VaultError.unsafeLocation }
        if owned {
            guard info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
                  !strict || info.st_mode & 0o777 == 0o700 else { throw VaultError.unsafeLocation }
        }
        // Foundation may shorten /private/var back to /var, which fails
        // O_NOFOLLOW_ANY for private macOS temporary workspaces.
        guard let path = realpath(url.path, nil) else { throw VaultError.unsafeLocation }
        defer { free(path) }
        let canonical = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        let check = try attributes(canonical)
        guard check.st_dev == info.st_dev, check.st_ino == info.st_ino else { throw VaultError.changed }
        return canonical
    }

    private static func verify(_ info: stat, maximum: Int, local: Bool) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw VaultError.unsafeLocation }
        if local {
            guard info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600 else { throw VaultError.unsafeLocation }
        }
        guard info.st_size >= 0, info.st_size <= maximum else { throw VaultError.tooLarge }
    }

    static func read(_ url: URL, maximum: Int, local: Bool) throws -> Data {
        guard url.isFileURL else { throw VaultError.unsafeLocation }
        let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | (local ? O_NOFOLLOW_ANY : O_NOFOLLOW)
        let fd = Darwin.open(url.path, flags)
        guard fd >= 0 else { throw VaultError.unsafeLocation }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw VaultError.unsafeLocation }
        try verify(info, maximum: maximum, local: local)
        let bytes = try file.read(upToCount: Int(info.st_size) + 1) ?? Data()
        guard bytes.count == info.st_size else { throw VaultError.changed }
        return bytes
    }

    static func write(_ data: Data, to url: URL) throws {
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw VaultError.writeFailed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
        } catch {
            try? file.close()
            try? FileManager.default.removeItem(at: url)
            throw VaultError.writeFailed
        }
    }

    /// Enumerate only the immediate workspace and known profile directories.
    /// Reject unsafe profile folders rather than silently producing an incomplete backup.
    private static func inventory(_ root: URL) throws -> [String: [URL]] {
        let files = FileManager.default
        let local = try directory(root)
        let items = try files.contentsOfDirectory(atPath: local.path)
        var result = [String: [URL]]()
        let original = items.filter(allowed)
        if !original.isEmpty {
            result[LocalProfiles.Profile.original.title] = original.map { local.appendingPathComponent($0) }
        }
        if items.contains("Profiles") {
            let profiles = try directory(local.appendingPathComponent("Profiles"), strict: true)
            for name in try files.contentsOfDirectory(atPath: profiles.path) where !name.hasPrefix(".") {
                guard try LocalProfiles.name(name) == name else { throw VaultError.unsafeLocation }
                let folder = try directory(profiles.appendingPathComponent(name), strict: true)
                let names = try files.contentsOfDirectory(atPath: folder.path)
                result[name] = names.filter(allowed).map { folder.appendingPathComponent($0) }
            }
        }
        return result
    }

    /// Avoid rereading unchanged ledgers for each automatic backup check.
    public static func changeToken(root: URL, settings: Data) throws -> String {
        var digest = SHA256()
        digest.update(data: settings)
        let tree = try inventory(root)
        for profile in tree.keys.sorted() {
            digest.update(data: Data(("\u{0}" + profile + "\u{0}").utf8))
            for url in (tree[profile] ?? []).sorted(by: { $0.path < $1.path }) {
                let info = try attributes(url)
                try verify(info, maximum: LedgerFileStore.backupLimitBytes, local: true)
                let date = info.st_mtimespec
                let token = "\(url.lastPathComponent):\(info.st_ino):\(info.st_size):\(date.tv_sec):\(date.tv_nsec)"
                digest.update(data: Data(token.utf8))
            }
        }
        return Data(digest.finalize()).base64EncodedString()
    }

    static func capture(root: URL, settings: Data) throws -> VaultPayload {
        var entries = [String: [String: Data]]()
        var remaining = limit - settings.count
        for (name, paths) in try inventory(root) {
            var files = [String: Data]()
            for url in paths {
                let maximum = min(remaining, LedgerFileStore.backupLimitBytes)
                let bytes = try read(url, maximum: maximum, local: true)
                files[url.lastPathComponent] = bytes
                remaining -= bytes.count
            }
            entries[name] = files
        }
        let payload = VaultPayload(created: Date(), settings: settings, entries: entries)
        try payload.validate()
        return payload
    }
}
