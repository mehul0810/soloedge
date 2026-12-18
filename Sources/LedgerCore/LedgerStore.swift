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
    case staleWorkspace
    case writerBusy
    case unsafeWriterDirectory
}

/// Validated records, independent of the file used to store them.
public struct LedgerSnapshot: Sendable {
    /// Compute once per immutable revision for both encoding and upgrade warnings.
    public private(set) var storageVersion = 1
    public var requiresFormat8: Bool { requiresDirectoryFormat8 || requiresExpenseFormat8 }

    /// In-memory identity for derived views. Never serialized.
    public let revision = UUID()
    public let companies: [ClientCompany]
    public let projects: [ClientProject]
    public let invoices: [Invoice]
    public let receipts: [ClientReceipt]
    public let payouts: [BankPayout]
    public let expenses: [Expense]
    public let retainers: [Retainer]
    public let corrections: [Correction]
    public let expenseReceipts: [ExpenseReceipt]
    // All snapshot records are immutable. Keep the indices built during validation
    // so multiple views can query the same revision without rebuilding them.
    private let reconciled: ReconciledLedger

    public init(invoices: [Invoice] = [], receipts: [ClientReceipt] = [],
                payouts: [BankPayout] = [], expenses: [Expense] = [],
                retainers: [Retainer] = [], companies: [ClientCompany] = [],
                projects: [ClientProject] = [], corrections: [Correction] = [],
                expenseReceipts: [ExpenseReceipt] = []) throws {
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
        self.corrections = corrections
        self.expenseReceipts = expenseReceipts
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
        reconciled = try ReconciledLedger(invoices: invoices, receipts: receipts, payouts: payouts,
                                          expenses: expenses, retainers: retainers)
        try validateExpenses()
        try validateHistory()
        try validateCycles()
        storageVersion = LedgerFileStore.version(for: self)
    }

    public var isEmpty: Bool {
        companies.isEmpty && projects.isEmpty && invoices.isEmpty && receipts.isEmpty &&
            payouts.isEmpty && expenses.isEmpty && retainers.isEmpty && corrections.isEmpty
    }

    public func reconciledLedger() throws -> ReconciledLedger {
        reconciled
    }

    private static func isUnique<Record, Key: Hashable>(
        _ records: [Record], by key: KeyPath<Record, Key>
    ) -> Bool {
        var keys: Set<Key> = []
        return records.allSatisfy { keys.insert($0[keyPath: key]).inserted }
    }
}

/// An opaque baseline for an exact snapshot read, including legacy bytes.
public struct LedgerRevision: Sendable {
    fileprivate let fileURL: URL
    fileprivate let bytes: Data?
}

/// A local snapshot file. Cooperating writers serialize at the directory and
/// compare exact starting bytes before an atomic replacement. Readers need no lock.
public struct LedgerFileStore: Sendable {
    public static let backupLimitBytes = 32 * 1024 * 1024
    private static let baseVersion = 1
    private static let itemizedVersion = 2
    private static let billingVersion = 3
    private static let expenseVersion = 4
    private static let gstVersion = 5
    public static let latestVersion = 8
    public let fileURL: URL

    public init(fileURL: URL) throws {
        guard fileURL.isFileURL else { throw LedgerStorageError.invalidFileURL }
        self.fileURL = fileURL
    }

    public func load() throws -> LedgerSnapshot {
        try Self.decode(Data(contentsOf: fileURL)).records
    }

    public func loadOrCreateEmpty() throws -> LedgerSnapshot { try readForUpdate().snapshot }

    public func readForUpdate() throws -> (snapshot: LedgerSnapshot, revision: LedgerRevision) {
        let bytes = try readCurrentBytes()
        let snapshot = try bytes.map { try Self.decode($0).records } ?? LedgerSnapshot()
        return (snapshot, LedgerRevision(fileURL: fileURL.standardizedFileURL, bytes: bytes))
    }

    /// Without a baseline, save is create-only. Replacements require the exact
    /// version read by the caller, not a fresh read at the time of writing.
    @discardableResult
    public func save(_ snapshot: LedgerSnapshot, replacing revision: LedgerRevision? = nil) throws -> LedgerRevision {
        let data = try Self.encode(snapshot)
        guard snapshot.storageVersion < Self.billingVersion || data.count <= Self.backupLimitBytes else {
            throw LedgerStorageError.backupTooLarge
        }
        return try withExclusiveWriter {
            let current = try readCurrentBytes()
            // Preserve the original error for corrupt or unsupported documents.
            if let current { _ = try Self.decode(current) }
            guard revision.map({ $0.fileURL == fileURL.standardizedFileURL }) ?? true,
                  current == revision?.bytes else {
                throw LedgerStorageError.staleWorkspace
            }
            try writeAtomically(data, onlyIfNew: current == nil)
            return LedgerRevision(fileURL: fileURL.standardizedFileURL, bytes: data)
        }
    }

    private func readCurrentBytes() throws -> Data? {
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func withExclusiveWriter<Result>(_ operation: () throws -> Result) throws -> Result {
        // Lock the stable directory inode, not the file inode renamed during save.
        // No lock file is created, and closing the descriptor (even on crash) releases the lock.
        let directory = fileURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let descriptor = directory.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { _ = Darwin.close(descriptor) }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0, attributes.st_uid == geteuid(),
              attributes.st_mode & 0o022 == 0 else { throw LedgerStorageError.unsafeWriterDirectory }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            if code == EWOULDBLOCK { throw LedgerStorageError.writerBusy }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return try operation()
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

    public static func exportReceipt(_ receipt: ExpenseReceipt, to destination: URL) throws {
        guard destination.pathExtension.lowercased() == (receipt.name as NSString).pathExtension.lowercased() else {
            throw ExpenseError.invalidReceipt
        }
        try LedgerFileStore(fileURL: destination).writeAtomically(receipt.data, onlyIfNew: true)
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
    @discardableResult
    public func restore(from data: Data) throws -> LedgerRevision {
        try restore(Self.previewBackup(data))
    }

    @discardableResult
    public func restore(_ preview: LedgerBackupPreview) throws -> LedgerRevision {
        let bytes = try Self.encode(preview.records)
        guard bytes.count <= Self.backupLimitBytes else { throw LedgerStorageError.backupTooLarge }
        return try withExclusiveWriter {
            try writeAtomically(bytes, onlyIfNew: true)
            return LedgerRevision(fileURL: fileURL.standardizedFileURL, bytes: bytes)
        }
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
        let corrections: [Correction]?
        let expenseReceipts: [ExpenseReceipt]?
    }

    fileprivate static func version(for snapshot: LedgerSnapshot) -> Int {
        if snapshot.requiresFormat8 { return 8 }
        if snapshot.requiresFormat7 { return 7 }
        if snapshot.requiresFormat6 { return 6 }
        if snapshot.requiresGSTFormat { return gstVersion }
        if snapshot.requiresExpenseFormat { return expenseVersion }
        if snapshot.requiresBillingFormat { return billingVersion }
        return snapshot.invoices.contains { !$0.lines.isEmpty } ? itemizedVersion : baseVersion
    }

    private static func encode(_ snapshot: LedgerSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        // Dates use Foundation's default Double seconds since its 2001 reference date.
        encoder.outputFormatting = [.sortedKeys]
        // Version 1 readers ignore optional line fields. A document that has
        // any line items must use a version those readers reject before decoding.
        let version = snapshot.storageVersion
        return try encoder.encode(SnapshotDocument(version: version, invoices: snapshot.invoices,
                                             receipts: snapshot.receipts, payouts: snapshot.payouts,
                                             expenses: snapshot.expenses, retainers: snapshot.retainers,
                                             companies: snapshot.companies, projects: snapshot.projects,
                                             corrections: version >= billingVersion ? snapshot.corrections : nil,
                                             expenseReceipts: version >= expenseVersion ? snapshot.expenseReceipts : nil))
    }

    private static func decode(_ data: Data) throws -> LedgerBackupPreview {
        let decoder = JSONDecoder()
        let version = try decoder.decode(Header.self, from: data).version
        guard (baseVersion...latestVersion).contains(version) else {
            throw LedgerStorageError.unsupportedVersion(version)
        }
        let document = try decoder.decode(SnapshotDocument.self, from: data)
        // An early prototype used optional lines in version 1. Preserve those
        // records on read; an explicit save or backup writes version 2.
        let records = try LedgerSnapshot(invoices: document.invoices, receipts: document.receipts,
                                         payouts: document.payouts, expenses: document.expenses,
                                         retainers: document.retainers, companies: document.companies ?? [],
                                         projects: document.projects ?? [], corrections: document.corrections ?? [],
                                         expenseReceipts: document.expenseReceipts ?? [])
        guard records.requiresFormat8 == (version == 8),
              version > 7 || records.requiresFormat7 == (version == 7),
              version > 6 || records.requiresFormat6 == (version == 6),
              version > gstVersion || records.requiresGSTFormat == (version == gstVersion),
              (document.corrections != nil) == (version >= billingVersion),
              (document.expenseReceipts != nil) == (version >= expenseVersion),
              version >= gstVersion || records.requiresExpenseFormat == (version == expenseVersion),
              !records.requiresBillingFormat || version >= billingVersion else {
            throw BillingError.invalidCorrection
        }
        return LedgerBackupPreview(version: version, records: records)
    }
}
