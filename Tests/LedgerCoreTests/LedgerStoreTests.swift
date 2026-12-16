import Foundation
import Testing
import LedgerCore

@Suite struct LedgerStoreTests {
    private let day = Date(timeIntervalSinceReferenceDate: 823_200_000)
    private let exact = Decimal(string: "1234567890.1234567890123456789")!

    private func records() throws -> LedgerSnapshot {
        let platform = try PaymentSource(platform: "Example platform", account: "fixture", kind: .intermediary)
        let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                                  total: Money(exact, "USD"), issued: day, due: day + 2)
        let receipt = try ClientReceipt(reference: TransactionReference(source: platform, externalID: "receipt-1"),
                                        invoiceID: invoice.id, gross: Money(100, "USD"),
                                        fee: Money(5, "USD"), receivedAt: day + 0.123456789)
        let payout = try BankPayout(reference: TransactionReference(source: platform, externalID: "payout-1"),
                                    receiptReferences: [receipt.reference], bankAmount: Money(7800, "INR"),
                                    depositedAt: day + 1)
        let expense = try Expense(money: Money(Decimal(string: "0.1")!, "USD"), date: day + 2)
        let retainer = try Retainer(id: UUID(), amountPerTerm: Money(12000, "USD"),
                                    monthsPerTerm: 12, startsAt: day)
        return try LedgerSnapshot(invoices: [invoice], receipts: [receipt], payouts: [payout],
                                  expenses: [expense], retainers: [retainer])
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func roundTripReopensAndRestoresExactRecordsAndReports() throws {
        try withDirectory { dir in
            let snapshot = try records()
            let primary = dir.appendingPathComponent("primary.json")
            try LedgerFileStore(fileURL: primary).save(snapshot)

            let reopened = try LedgerFileStore(fileURL: primary)
            let loaded = try reopened.load()
            #expect(loaded.invoices[0].total.amount == exact)
            #expect(loaded.invoices[0].id == snapshot.invoices[0].id)
            #expect(loaded.invoices[0].companyID == snapshot.invoices[0].companyID)
            #expect(loaded.invoices[0].projectID == snapshot.invoices[0].projectID)
            #expect(loaded.receipts == snapshot.receipts)
            #expect(loaded.payouts == snapshot.payouts)
            #expect(loaded.expenses[0].id == snapshot.expenses[0].id)
            #expect(loaded.retainers[0].id == snapshot.retainers[0].id)

            let pending = try loaded.reconciledLedger().report(DateInterval(start: day, duration: 1))
            #expect(pending.pendingPayouts == ["USD": 95])
            let closing = try loaded.reconciledLedger().report(DateInterval(start: day, duration: 3))
            #expect(closing.pendingPayouts.isEmpty)
            #expect(closing.bankDeposits == ["INR": 7800])
            #expect(closing.fees == ["USD": 5])
            #expect(closing.closingMRR == ["USD": 1000])
            #expect(closing.invoiceTotals["USD"]?.spent == Decimal(string: "0.1"))

            let export = try reopened.exportData()
            let root = try #require(JSONSerialization.jsonObject(with: export) as? [String: Any])
            let invoice = try #require((root["invoices"] as? [[String: Any]])?.first)
            #expect((invoice["total"] as? [String: String])?["amount"] == "1234567890.1234567890123456789")
            #expect(root["version"] as? Int == 1)

            let backupTarget = try LedgerFileStore(fileURL: dir.appendingPathComponent("restored.json"))
            try backupTarget.restore(from: export)
            #expect(try backupTarget.exportData() == export)
            let attributes = try FileManager.default.attributesOfItem(atPath: backupTarget.fileURL.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) ==
                    ["primary.json", "restored.json"])
        }
    }

    @Test func badBackupsNeverReplacePrimary() throws {
        try withDirectory { dir in
            let file = dir.appendingPathComponent("ledger.json")
            let store = try LedgerFileStore(fileURL: file)
            try store.save(records())
            let before = try Data(contentsOf: file)
            let root = try #require(JSONSerialization.jsonObject(with: before) as? [String: Any])

            #expect(throws: (any Error).self) { try store.restore(from: Data("{".utf8)) }
            var future = root
            future["version"] = LedgerFileStore.latestVersion + 1
            #expect(throws: LedgerStorageError.unsupportedVersion(LedgerFileStore.latestVersion + 1)) {
                try store.restore(from: JSONSerialization.data(withJSONObject: future))
            }

            let receipts = try #require(root["receipts"] as? [[String: Any]])
            var change = try #require(receipts.first)
            var duplicate = root
            duplicate["receipts"] = receipts + receipts
            #expect(throws: LedgerStorageError.duplicateRecord) {
                try store.restore(from: JSONSerialization.data(withJSONObject: duplicate))
            }
            change["gross"] = ["amount": "150", "currency": "USD"]
            duplicate["receipts"] = receipts + [change]
            #expect(throws: LedgerStorageError.duplicateRecord) {
                try store.restore(from: JSONSerialization.data(withJSONObject: duplicate))
            }

            for gross: [String: Any] in [
                ["amount": "100garbage", "currency": "USD"], ["amount": 100, "currency": "USD"],
                ["amount": "100", "currency": "ZZZ"], ["amount": "0", "currency": "USD"],
                ["amount": "1", "currency": "USD"] // Less than the recorded fee.
            ] {
                change["gross"] = gross
                var invalid = root
                invalid["receipts"] = [change]
                #expect(throws: (any Error).self) {
                    try store.restore(from: JSONSerialization.data(withJSONObject: invalid))
                }
            }
            var unmatched = root
            unmatched["receipts"] = [[String: Any]]()
            #expect(throws: ReconciliationError.invalidPayout) {
                try store.restore(from: JSONSerialization.data(withJSONObject: unmatched))
            }
            var repeatedMatch = root
            var payout = try #require((root["payouts"] as? [[String: Any]])?.first)
            let matches = try #require(payout["receiptReferences"] as? [[String: Any]])
            payout["receiptReferences"] = matches + matches
            repeatedMatch["payouts"] = [payout]
            #expect(throws: LedgerStorageError.duplicateRecord) {
                try store.restore(from: JSONSerialization.data(withJSONObject: repeatedMatch))
            }
            #expect(try Data(contentsOf: file) == before)
        }
    }

    @Test func backupPreviewAndCreateOnlyRestoreNeverOverwrite() throws {
        try withDirectory { dir in
            let primary = try LedgerFileStore(fileURL: dir.appendingPathComponent("primary.soloedge.json"))
            try primary.save(records())
            let original = try Data(contentsOf: primary.fileURL)
            let backup = dir.appendingPathComponent("private.soloedge.json")
            try primary.saveBackup(to: backup)
            let bytes = try Data(contentsOf: backup)
            #expect(bytes == original)
            let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
            let preview = try LedgerFileStore.previewBackup(bytes)
            #expect(preview.version == 1 && preview.invoices == 1 && preview.receipts == 1)
            #expect(try Data(contentsOf: primary.fileURL) == original)

            #expect(throws: LedgerStorageError.destinationExists) {
                try primary.saveBackup(to: backup)
            }
            #expect(throws: LedgerStorageError.destinationExists) {
                try primary.saveBackup(to: primary.fileURL)
            }
            #expect(throws: LedgerStorageError.destinationExists) { try primary.restore(preview) }
            #expect(try Data(contentsOf: primary.fileURL) == original)

            let fresh = try LedgerFileStore(fileURL: dir.appendingPathComponent("new.soloedge.json"))
            var reopened = try InvoiceWorkspace(store: fresh)
            #expect(reopened.canRestoreBackup && !fresh.hasSavedLedger)
            #expect(throws: (any Error).self) { try fresh.restore(from: Data("broken".utf8)) }
            #expect(!fresh.hasSavedLedger)
            try reopened.restoreBackup(preview)
            #expect(!reopened.canRestoreBackup)
            #expect(try fresh.exportData() == original)
            #expect(try Data(contentsOf: backup) == bytes)
        }
    }

    @Test func failedOpenLeavesOriginalIntactWhenRecoveringToSeparateWorkspace() throws {
        try withDirectory { dir in
            let primary = try LedgerFileStore(fileURL: dir.appendingPathComponent("primary.json"))
            let synthetic = try records()
            try primary.save(synthetic)
            let backup = dir.appendingPathComponent("backup.json")
            try primary.saveBackup(to: backup)
            let backupBytes = try Data(contentsOf: backup)
            let unreadable = Data(#"{"version":\#(LedgerFileStore.latestVersion + 1)}"#.utf8)
            try unreadable.write(to: primary.fileURL)

            #expect(throws: LedgerStorageError.unsupportedVersion(LedgerFileStore.latestVersion + 1)) {
                _ = try InvoiceWorkspace(store: primary)
            }
            let preview = try LedgerFileStore.previewBackup(backupBytes)
            #expect(throws: LedgerStorageError.destinationExists) { try primary.restore(preview) }

            let recoveryDir = dir.appendingPathComponent("recovered", isDirectory: true)
            try FileManager.default.createDirectory(at: recoveryDir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let newFile = recoveryDir.appendingPathComponent(primary.fileURL.lastPathComponent)
            let destination = try LedgerFileStore(fileURL: newFile)
            var workspace = try InvoiceWorkspace(store: destination)
            try workspace.restoreBackup(preview)

            let reopened = try InvoiceWorkspace(store: LedgerFileStore(fileURL: newFile))
            #expect(reopened.snapshot.invoices.map(\.id) == synthetic.invoices.map(\.id))
            #expect(reopened.snapshot.payouts.map(\.reference) == synthetic.payouts.map(\.reference))
            #expect(reopened.snapshot.retainers.map(\.id) == synthetic.retainers.map(\.id))
            #expect(try destination.exportData() == backupBytes)
            #expect(try Data(contentsOf: primary.fileURL) == unreadable)
            #expect(try Data(contentsOf: backup) == backupBytes)
        }
    }

    @Test func staleWorkspaceCannotReplaceAnotherWorkspacesExpense() throws {
        try withDirectory { dir in
            let store = try LedgerFileStore(fileURL: dir.appendingPathComponent("fixture.soloedge.json"))
            try store.save(LedgerSnapshot())
            var a = try InvoiceWorkspace(store: store)
            var b = try InvoiceWorkspace(store: store)
            try a.recordExpense(amount: "10", currency: "INR", date: .now)
            let committed = try Data(contentsOf: store.fileURL)
            #expect(throws: LedgerStorageError.staleWorkspace) {
                try b.recordExpense(amount: "20", currency: "INR", date: .now)
            }
            #expect(b.snapshot.expenses.isEmpty)
            #expect(try Data(contentsOf: store.fileURL) == committed)
            #expect(throws: LedgerStorageError.staleWorkspace) { try store.save(LedgerSnapshot()) }
            var reopened = try InvoiceWorkspace(store: store)
            try reopened.recordExpense(amount: "20", currency: "INR", date: .now)
            #expect(try store.load().expenses.map { $0.money.decimalText } == ["10", "20"])
        }
    }

    @Test func saveRefusesToOverwriteExistingUnreadableFormat() throws {
        try withDirectory { dir in
            let file = dir.appendingPathComponent("ledger.json")
            let store = try LedgerFileStore(fileURL: file)
            let future = Data(#"{"version":\#(LedgerFileStore.latestVersion + 1)}"#.utf8)
            try future.write(to: file)
            #expect(throws: LedgerStorageError.unsupportedVersion(LedgerFileStore.latestVersion + 1)) {
                try store.save(LedgerSnapshot())
            }
            #expect(try Data(contentsOf: file) == future)
        }
    }
}
