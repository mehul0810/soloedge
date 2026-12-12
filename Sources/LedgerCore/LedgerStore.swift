import Darwin
import Foundation

public enum LedgerStorageError: Error, Equatable {
    case invalidFileURL
    case unsupportedVersion(Int)
    case duplicateRecord
    case nonFiniteDate
    case unableToWriteTemporaryFile
    case destinationExists
    case backupTooLarge
    case privatePermissionsUnavailable
}

/// Validated records, independent of the file used to store them.
public struct LedgerSnapshot: Sendable {
    public let companies: [ClientCompany]
    public let projects: [ClientProject]
    public let invoices: [Invoice]
    public let receipts: [ClientReceipt]
    public let payouts: [BankPayout]
    public let expenses: [Expense]
    public let retainers: [Retainer]

    public init(invoices: [Invoice] = [], receipts: [ClientReceipt] = [],
                payouts: [BankPayout] = [], expenses: [Expense] = [],
                retainers: [Retainer] = [], companies: [ClientCompany] = [],
                projects: [ClientProject] = []) throws {
        // Reconciliation can replay exact duplicates, but a stored record set must not contain any.
        guard Self.isUnique(invoices, by: \.id), Self.isUnique(receipts, by: \.reference),
              Self.isUnique(payouts, by: \.reference), Self.isUnique(expenses, by: \.id),
              Self.isUnique(retainers, by: \.id), Self.isUnique(companies, by: \.id),
              Self.isUnique(projects, by: \.id) else { throw LedgerStorageError.duplicateRecord }
        let companyIDs = Set(companies.map(\.id))
        guard projects.allSatisfy({ companyIDs.contains($0.companyID) }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        // Imported reporting-only snapshots can contain invoice IDs without named records.
        guard invoices.allSatisfy({ invoice in
            guard let project = projectsByID[invoice.projectID] else {
                return !companyIDs.contains(invoice.companyID)
            }
            return project.companyID == invoice.companyID
        }) else { throw InvoiceWorkspaceError.invalidProject }
        guard retainers.allSatisfy({ retainer in
            retainer.projectID.map { projectsByID[$0] != nil } ?? true
        }) else { throw InvoiceWorkspaceError.invalidProject }
        self.companies = companies
        self.projects = projects
        let dates = invoices.flatMap { [$0.issued, $0.due] } + receipts.map(\.receivedAt)
            + payouts.map(\.depositedAt) + expenses.map(\.date)
            + retainers.flatMap { [$0.startsAt] + ($0.endsAt.map { [$0] } ?? []) }
        guard dates.allSatisfy({ $0.timeIntervalSinceReferenceDate.isFinite }) else {
            throw LedgerStorageError.nonFiniteDate
        }
        (self.invoices, self.receipts, self.payouts, self.expenses, self.retainers) =
            (invoices, receipts, payouts, expenses, retainers)
        _ = try reconciledLedger()
    }

    public var isEmpty: Bool {
        companies.isEmpty && projects.isEmpty && invoices.isEmpty && receipts.isEmpty &&
            payouts.isEmpty && expenses.isEmpty && retainers.isEmpty
    }

    public func reconciledLedger() throws -> ReconciledLedger {
        try ReconciledLedger(invoices: invoices, receipts: receipts, payouts: payouts,
                             expenses: expenses, retainers: retainers)
    }

    private static func isUnique<Record, Key: Hashable>(
        _ records: [Record], by key: KeyPath<Record, Key>
    ) -> Bool {
        var keys: Set<Key> = []
        return records.allSatisfy { keys.insert($0[keyPath: key]).inserted }
    }
}

/// A local, single-writer snapshot file in an app-owned directory.
/// Callers serialize logical read/modify/write operations.
/// A successful save atomically replaces the previous file; this is not a transaction or sync engine.
public struct LedgerFileStore: Sendable {
    public static let backupLimitBytes = 32 * 1024 * 1024
    private static let baseVersion = 1
    private static let itemizedVersion = 2
    public let fileURL: URL

    public init(fileURL: URL) throws {
        guard fileURL.isFileURL else { throw LedgerStorageError.invalidFileURL }
        self.fileURL = fileURL
    }

    public func load() throws -> LedgerSnapshot {
        try Self.decode(Data(contentsOf: fileURL)).records
    }

    public func loadOrCreateEmpty() throws -> LedgerSnapshot {
        do {
            return try load()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return try LedgerSnapshot()
        }
    }

    public func save(_ snapshot: LedgerSnapshot) throws {
        let data = try Self.encode(snapshot)
        // Preserve an existing corrupt or newer-version file instead of destroying evidence.
        do {
            _ = try load()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First save.
        }
        try writeAtomically(data)
    }

    private func writeAtomically(_ data: Data, onlyIfNew: Bool = false) throws {
        let manager = FileManager.default
        // Stage on the same volume. Neither the staged file nor the replacement
        // should inherit a potentially permissive process umask.
        let staging = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".soloedge-save-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        func requirePermissions(_ permissions: Int, at url: URL) throws {
            let attributes = try manager.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
            guard mode == permissions else { throw LedgerStorageError.privatePermissionsUnavailable }
        }
        try requirePermissions(0o700, at: staging)
        let stagedFile = staging.appendingPathComponent("snapshot.json")
        guard manager.createFile(atPath: stagedFile.path, contents: data,
                                 attributes: [.posixPermissions: 0o600]) else {
            throw LedgerStorageError.unableToWriteTemporaryFile
        }
        try requirePermissions(0o600, at: stagedFile)
        try stagedFile.withUnsafeFileSystemRepresentation { source in
            try fileURL.withUnsafeFileSystemRepresentation { destination in
                guard let source, let destination else { throw LedgerStorageError.invalidFileURL }
                let result = onlyIfNew
                    ? Darwin.renamex_np(source, destination, UInt32(RENAME_EXCL))
                    : Darwin.rename(source, destination)
                guard result == 0 else {
                    let code = errno
                    if onlyIfNew && code == EEXIST { throw LedgerStorageError.destinationExists }
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
            }
        }
    }

    /// Export is explicit: it produces a plaintext copy containing the snapshot's records.
    public func exportData() throws -> Data {
        try Self.encode(load())
    }

    /// Creates a sensitive plaintext backup at a new destination. Existing entries
    /// are left alone, even if they appear after the user selected the destination.
    public func saveBackup(to destination: URL) throws {
        let data = try exportData()
        guard data.count <= Self.backupLimitBytes else { throw LedgerStorageError.backupTooLarge }
        try LedgerFileStore(fileURL: destination).writeAtomically(data, onlyIfNew: true)
    }

    /// Checks format and ledger consistency without writing to either file.
    public static func previewBackup(_ data: Data) throws -> LedgerBackupPreview {
        guard data.count <= backupLimitBytes else { throw LedgerStorageError.backupTooLarge }
        return try decode(data)
    }

    /// A backup can initialize a new ledger, never replace an existing file.
    public func restore(from data: Data) throws {
        try restore(Self.previewBackup(data))
    }

    public func restore(_ preview: LedgerBackupPreview) throws {
        try writeAtomically(Self.encode(preview.records), onlyIfNew: true)
    }

    public var hasSavedLedger: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    private struct Header: Decodable { let version: Int }

    private struct SnapshotDocument: Codable {
        let version: Int
        let invoices: [Invoice]
        let receipts: [ClientReceipt]
        let payouts: [BankPayout]
        let expenses: [Expense]
        let retainers: [Retainer]
        let companies: [ClientCompany]?
        let projects: [ClientProject]?
    }

    private static func encode(_ snapshot: LedgerSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        // Dates use Foundation's default Double seconds since its 2001 reference date.
        encoder.outputFormatting = [.sortedKeys]
        // Version 1 readers ignore optional line fields. A document that has
        // any line items must use a version those readers reject before decoding.
        let version = snapshot.invoices.contains { !$0.lines.isEmpty } ? itemizedVersion : baseVersion
        return try encoder.encode(SnapshotDocument(version: version, invoices: snapshot.invoices,
                                             receipts: snapshot.receipts, payouts: snapshot.payouts,
                                             expenses: snapshot.expenses, retainers: snapshot.retainers,
                                             companies: snapshot.companies, projects: snapshot.projects))
    }

    private static func decode(_ data: Data) throws -> LedgerBackupPreview {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard version == baseVersion || version == itemizedVersion else {
            throw LedgerStorageError.unsupportedVersion(version)
        }
        let document = try decoder.decode(SnapshotDocument.self, from: data)
        // An early prototype used optional lines in version 1. Preserve those
        // records on read; an explicit save or backup writes version 2.
        let records = try LedgerSnapshot(invoices: document.invoices, receipts: document.receipts,
                                         payouts: document.payouts, expenses: document.expenses,
                                         retainers: document.retainers, companies: document.companies ?? [],
                                         projects: document.projects ?? [])
        return LedgerBackupPreview(version: version, records: records)
    }
}
