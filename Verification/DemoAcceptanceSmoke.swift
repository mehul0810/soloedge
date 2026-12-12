import Foundation

@main struct DemoAcceptanceSmoke {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 3, "Usage: DemoAcceptanceSmoke DEMO_DIRECTORY EMPTY_DEMO_DIRECTORY")
        func location(_ directory: String) throws -> LedgerFileStore {
            let prepared = try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", directory],
                                                             applicationSupport: { throw LedgerLaunchError.invalidArguments })
            precondition(prepared.isDemo)
            return try LedgerFileStore(fileURL: prepared.fileURL)
        }
        let store = try location(args[1])
        let empty = try location(args[2])
        var model = try InvoiceWorkspace(store: store)
        let directory = store.fileURL.deletingLastPathComponent()
        let csv = directory.appendingPathComponent("demo-payments.csv")
        let invalidCSV = directory.appendingPathComponent("demo-payments-invalid.csv")
        let before = try Data(contentsOf: store.fileURL)
        let invalid = try PaymentCSV.preview(Data(contentsOf: invalidCSV), in: model.snapshot, timeZone: .current)
        precondition(invalid.hasErrors && invalid.readyCount == 3)
        do {
            try model.commitPaymentImport(invalid)
            preconditionFailure("Accepted an invalid demo CSV")
        } catch PaymentCSVError.invalidRows {}
        let after = try Data(contentsOf: store.fileURL)
        precondition(after == before)
        let data = try Data(contentsOf: csv)
        let pending = try PaymentCSV.preview(data, in: model.snapshot, timeZone: .current)
        let imported = try model.commitPaymentImport(pending)
        precondition(imported == 3)
        let duplicate = try PaymentCSV.preview(data, in: model.snapshot, timeZone: .current)
        let replayed = try model.commitPaymentImport(duplicate)
        precondition(replayed == 0)
        let matches = try model.snapshot.reconciledLedger().unsettledReceipts
        precondition(matches.count == 2)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let may = calendar.date(from: DateComponents(year: 2027, month: 5, day: 1))!
        try model.recordPlatformSettlement(source: matches[0].reference.source, reference: "demo-payout",
                                           receiptReferences: Set(matches.map(\.reference)), bankAmount: "24442.55",
                                           bankCurrency: "INR", depositedAt: may)

        let april = calendar.date(from: DateComponents(year: 2027, month: 4, day: 15))!
        let period = try ReportPeriod.month.interval(containing: april, in: .current)
        let reports = try model.snapshot.reconciledLedger()
        let aprilReport = try reports.report(period)
        precondition(aprilReport.pendingPayouts == ["USD": 295])
        precondition(aprilReport.cashActivity["INR"]?.net == Decimal(string: "195.45"))
        precondition(aprilReport.closingMRR == ["USD": 100])
        let quarter = try ReportPeriod.quarter.interval(containing: april, in: .current)
        let quarterly = try reports.report(quarter)
        precondition(quarterly.pendingPayouts.isEmpty)
        precondition(quarterly.cashActivity["INR"]?.net == Decimal(string: "24638"))
        precondition(quarterly.invoiceTotals["USD"]?.received == Decimal(string: "300.50"))
        let summary = try ShareableBusinessSummary.json(from: model.snapshot, period: .quarter,
                                                        containing: april, timeZone: .current)
        precondition(!String(decoding: summary, as: UTF8.self).contains("Fictional Design Studio"))
        let draft = model.snapshot.invoices.first(where: \.isDraft)!
        let pdf = try InvoicePDF.render(invoiceID: draft.id, in: model.snapshot, timeZone: .current)
        precondition(pdf.starts(with: Data("%PDF".utf8)))
        let backup = directory.appendingPathComponent("demo-acceptance-backup.soloedge.json")
        try model.saveBackup(to: backup)
        let preview = try LedgerFileStore.previewBackup(Data(contentsOf: backup))
        var restored = try InvoiceWorkspace(store: empty)
        precondition(restored.canRestoreBackup)
        try restored.restoreBackup(preview)
        let restoredData = try empty.exportData()
        let originalData = try store.exportData()
        precondition(restoredData == originalData)
        print("Generated disposable fixtures verified: invalid and replay CSV, bundled payout, INR and USD reports, MRR, PDF bytes, safe summary and backup restore.")
    }
}
