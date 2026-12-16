import Foundation

/// One timed pass per size. Excludes fixture generation. No user files or services.
@main struct PerformanceSmoke {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        var columns = "records bytes create_ms open_ms replace_ms reconcile_ms report_ms six_months_ms insights_ms"
        #if OVERVIEW_BENCHMARK
        columns += " overview_median_ms"
        #endif
        print(columns)
        for count in [1_000, 10_000, 50_000] {
            try benchmark(count, in: folder)
        }
    }

    private static func benchmark(_ count: Int, in folder: URL) throws {
        let store = try LedgerFileStore(fileURL: folder.appendingPathComponent("\(count).json"))
        let calendar = AccountingCalendar.calendar(in: .gmt)
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        let months = try (0..<6).map {
            try ReportPeriod.month.interval(containing: calendar.date(byAdding: .month, value: $0, to: start)!, in: .gmt)
        }
        let input = try fixture(count / 10, start: start)
        var values = [String(count)]
        func measure<T>(_ operation: () throws -> T) rethrows -> T {
            let before = DispatchTime.now().uptimeNanoseconds
            let result = try operation()
            let elapsed = DispatchTime.now().uptimeNanoseconds - before
            values.append(String(format: "%.3f", Double(elapsed) / 1_000_000))
            return result
        }
        _ = try measure { try store.save(input) }
        let bytes = try store.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        values.insert(String(bytes), at: 1)
        let opened = try measure { try store.readForUpdate() }
        _ = try measure { try store.save(opened.snapshot, replacing: opened.revision) }
        let ledger = try measure { try opened.snapshot.reconciledLedger() }
        let report = try measure { try ledger.report(DateInterval(start: start, end: months[5].end)) }
        let trend = try measure { try months.map { try ledger.report($0) } }
        let insights = try measure {
            try opened.snapshot.insights(period: .quarter, containing: months[5].start, timeZone: .gmt)
        }
        let batches = Decimal(count / 10)
        precondition(report.invoiceTotals["USD"]?.outstanding == 100 * batches)
        precondition(report.fees["USD"] == 4 * batches)
        precondition(report.bankDeposits["INR"] == 500 * batches)
        precondition(trend.reduce(Decimal.zero) { $0 + ($1.bankDeposits["USD"] ?? 0) } == 196 * batches)
        precondition(insights["USD"]?.months.reduce(Decimal.zero) { $0 + $1.net } == 186 * batches)
        precondition(insights["USD"]?.clients.reduce(Decimal.zero) { $0 + $1.outstanding } == 100 * batches)
        #if OVERVIEW_BENCHMARK
        let median = try PerformanceOverview.measure(opened.snapshot, months: months, calendar: calendar)
        values.append(String(format: "%.3f", median))
        #endif
        print(values.joined(separator: " "))
    }

    // Ten transactions per batch. Two processor payments settle together,
    // one payment goes directly to the bank and one invoice remains unpaid.
    private static func fixture(_ batches: Int, start: Date) throws -> LedgerSnapshot {
        let companies = try (0..<20).map { try ClientCompany(name: "Example \($0)") }
        let projects = try companies.map { try ClientProject(companyID: $0.id, name: "Sample") }
        let bank = try PaymentSource(platform: "Bank", account: "Test", kind: .directBank)
        let processor = try PaymentSource(platform: "Processor", account: "Test", kind: .intermediary)
        var invoices = [Invoice](), receipts = [ClientReceipt](), payouts = [BankPayout](), expenses = [Expense]()
        for batch in 0..<batches {
            let project = projects[batch % projects.count]
            let date = start.addingTimeInterval(Double(batch % 175) * 86400)
            var references = Set<TransactionReference>()
            for i in 0..<4 {
                let amount = try i == 2 ? Money(500, "INR") : Money(100, "USD")
                let invoice = try Invoice(id: UUID(), companyID: project.companyID, projectID: project.id,
                                          total: amount, issued: date, due: date.addingTimeInterval(14 * 86400))
                invoices.append(invoice)
                guard i < 3 else { continue }
                let ref = try TransactionReference(source: i == 2 ? bank : processor, externalID: "R-\(batch)-\(i)")
                if i < 2 { references.insert(ref) }
                receipts.append(try ClientReceipt(reference: ref, invoiceID: invoice.id, gross: amount,
                                                  fee: i < 2 ? Money(2, "USD") : nil, receivedAt: date))
            }
            payouts.append(try BankPayout(reference: TransactionReference(source: processor, externalID: "P-\(batch)"),
                                          receiptReferences: references, bankAmount: Money(196, "USD"),
                                          depositedAt: date.addingTimeInterval(2 * 86400)))
            expenses.append(Expense(money: try Money(10, "USD"), date: date, category: .hosting))
            expenses.append(Expense(money: try Money(50, "INR"), date: date, category: .office))
        }
        return try LedgerSnapshot(invoices: invoices, receipts: receipts, payouts: payouts, expenses: expenses,
                                  companies: companies, projects: projects)
    }
}
