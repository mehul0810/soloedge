import Darwin
import Foundation

public struct BackupCandidate: Identifiable, Sendable {
    public let url: URL
    public let modified: Date
    public let size: Int
    public var id: URL { url }

    /// List only direct children. Never decode an entire folder of private records.
    public static func list(in folder: URL) throws -> [Self] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])
        return files.compactMap { url -> Self? in
            guard url.lastPathComponent.lowercased().hasSuffix(".soloedge.json"),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date, let size = attrs[.size] as? Int else { return nil }
            return Self(url: folder.appendingPathComponent(url.lastPathComponent), modified: modified, size: size)
        }.sorted { $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified }
    }

    public static func preview(_ url: URL) throws -> LedgerBackupPreview {
        guard url.isFileURL else { throw LedgerStorageError.invalidFileURL }
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard fd >= 0 else { throw LedgerStorageError.invalidFileURL }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw LedgerStorageError.invalidFileURL
        }
        guard info.st_size <= LedgerFileStore.backupLimitBytes else { throw LedgerStorageError.backupTooLarge }
        let bytes = try file.read(upToCount: LedgerFileStore.backupLimitBytes + 1) ?? Data()
        guard bytes.count == info.st_size else { throw LedgerStorageError.invalidFileURL }
        return try LedgerFileStore.previewBackup(bytes)
    }
}

/// Recovered copies live beside the launch ledger. Demo sessions stay in their private temporary directory.
public struct RecoveryLibrary: Sendable {
    private let directory: URL

    public init(location: LedgerLaunchLocation) {
        directory = location.fileURL.deletingLastPathComponent()
    }

    public func recover(_ backup: LedgerBackupPreview) throws -> URL {
        let url = directory.appendingPathComponent("Recovered-\(UUID().uuidString).soloedge.json")
        try LedgerFileStore(fileURL: url).restore(backup)
        return url
    }

    public func copies() throws -> [BackupCandidate] {
        try BackupCandidate.list(in: directory).filter { isCopy($0.url) }
    }

    private func isCopy(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              name.hasPrefix("Recovered-"), name.hasSuffix(".soloedge.json"),
              UUID(uuidString: String(name.dropFirst("Recovered-".count).dropLast(".soloedge.json".count))) != nil,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attrs[.type] as? FileAttributeType == .typeRegular &&
               attrs[.posixPermissions] as? Int == 0o600 &&
               attrs[.ownerAccountID] as? Int == Int(geteuid()) &&
               attrs[.referenceCount] as? Int == 1
    }

    public func open(_ url: URL) throws -> InvoiceWorkspace {
        guard isCopy(url) else { throw LedgerStorageError.invalidFileURL }
        let model = try InvoiceWorkspace(store: LedgerFileStore(fileURL: url))
        guard !model.canRestoreBackup else { throw LedgerStorageError.invalidFileURL }
        return model
    }
}
