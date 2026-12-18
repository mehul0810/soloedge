import Foundation
import LedgerCore
import Testing

private func isolatedExpenses(_ body: (LedgerFileStore, URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                             attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(LedgerFileStore(fileURL: directory.appendingPathComponent("ledger.json")), directory)
}

@Test func monthlyExpenseRequiresConfirmationAndKeepsMonthEnd() throws {
    try isolatedExpenses { store, _ in
        var workspace = try InvoiceWorkspace(store: store)
        let calendar = AccountingCalendar.calendar(in: .gmt)
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2028, month: month, day: day))!
        }
        let legacy = try workspace.recordExpense(amount: "10", currency: "INR", date: day(1, 1))
        #expect(legacy.category == nil)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 1)
        let seed = try workspace.recordExpense(amount: "9.99", currency: "USD", date: day(1, 31), memo: "Host",
                                               category: .hosting, cadence: .monthly, receipt: nil)
        var document = try #require(JSONSerialization.jsonObject(with: store.exportData()) as? [String: Any])
        var rows = try #require(document["expenses"] as? [[String: Any]])
        var schedule = try #require(rows[1]["schedule"] as? [String: Any])
        schedule["index"] = 120000
        rows[1]["schedule"] = schedule
        document["expenses"] = rows
        #expect(throws: ExpenseError.invalidSchedule) {
            try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: document))
        }
        var stale = workspace
        #expect(seed.schedule?.nextDate(in: calendar) == day(2, 29))
        let feb = DateInterval(start: day(2, 1), end: day(3, 1))
        #expect(try store.load().reconciledLedger().report(feb).cashActivity.isEmpty)
        func confirm(_ model: inout InvoiceWorkspace) throws -> Expense {
            try model.recordExpense(amount: "12", currency: "USD", date: day(2, 29), memo: "Host",
                                    category: .hosting, cadence: .monthly, receipt: nil, repeating: seed)
        }
        let second = try confirm(&workspace)
        #expect(second.schedule?.nextDate(in: calendar) == day(3, 31))
        let before = try store.exportData()
        #expect(throws: ExpenseError.staleOccurrence) { try confirm(&workspace) }
        #expect(throws: LedgerStorageError.staleWorkspace) { try confirm(&stale) }
        #expect(try store.exportData() == before)
        let records = try store.load()
        #expect(try records.reconciledLedger().report(feb).cashActivity["USD"]?.expenses == 12)
        let totals = try records.categoryTotals(for: records.expenses)
        #expect(totals["USD"]?["Hosting"] == Decimal(string: "21.99"))
        #expect(totals["INR"]?["Uncategorized"] == 10)
        var plan = try #require(second.schedule)
        plan.stopped = true
        let stopped = Expense(id: second.id, money: second.money, date: second.date, memo: second.memo,
                              category: second.category, schedule: plan)
        try workspace.correct(.expense(second), replacingWith: .expense(stopped), reason: "Cancelled plan")
        #expect(try store.load().latestRecurringExpenses.first?.schedule?.nextDate(in: calendar) == nil)
        #expect(try store.load().expenses.count == 3)
    }
}

@Test func receiptSurvivesCorrectionsBackupAndRestoreWithoutSharing() throws {
    try isolatedExpenses { store, directory in
        var workspace = try InvoiceWorkspace(store: store)
        let date = Date(timeIntervalSince1970: 0)
        let company = try workspace.addCompany(name: "Example")
        let project = try workspace.addProject(name: "Demo", companyID: company.id)
        let draft = try workspace.addDraft(projectID: project.id, amount: "10", currency: "INR", issued: date, due: date)
        let pdf = try InvoicePDF.render(invoiceID: draft.id, in: workspace.snapshot, timeZone: .gmt)
        let file = try ExpenseReceipt(name: "private-example.pdf", data: pdf)
        let original = try workspace.recordExpense(amount: "10", currency: "INR", date: date, memo: "Private memo",
                                                    category: .equipment, cadence: nil, receipt: file)
        let corrected = Expense(id: original.id, money: original.money, date: date, category: .office, receiptID: file.id)
        try workspace.correct(.expense(original), replacingWith: .expense(corrected), reason: "Category")
        let summary = try ShareableBusinessSummary.json(from: workspace.snapshot, period: .month, containing: date, timeZone: .gmt)
        let text = String(decoding: summary, as: UTF8.self)
        #expect(!text.contains(file.name) && !text.contains("Private memo") && !text.contains(file.id.uuidString))
        try workspace.correct(.expense(corrected), replacingWith: nil, reason: "Duplicate")
        let backup = directory.appendingPathComponent("copy.json")
        try workspace.saveBackup(to: backup)
        let bytes = try Data(contentsOf: backup)
        let preview = try LedgerFileStore.previewBackup(bytes)
        #expect(preview.version == 4 && preview.expenses == 0 && preview.expenseReceipts == 1)
        let restored = try LedgerFileStore(fileURL: directory.appendingPathComponent("restored.json"))
        try restored.restore(preview)
        #expect(try restored.load().expenseReceipts == [file])
        let export = directory.appendingPathComponent("export.pdf")
        try LedgerFileStore.exportReceipt(file, to: export)
        #expect(throws: LedgerStorageError.destinationExists) { try LedgerFileStore.exportReceipt(file, to: export) }
        #expect(try Data(contentsOf: export) == pdf)
        let mode = try FileManager.default.attributesOfItem(atPath: export.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        json["version"] = 3
        #expect(throws: BillingError.invalidCorrection) {
            try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: json))
        }
        json["version"] = 4
        json["expenseReceipts"] = []
        #expect(throws: ExpenseError.invalidReceipt) {
            try LedgerFileStore.previewBackup(JSONSerialization.data(withJSONObject: json))
        }
    }
}

@Test func invalidReceiptAndOrphanLinksAreRejected() throws {
    #expect(throws: ExpenseError.invalidReceipt) { try ExpenseReceipt(name: "photo.jpg", data: Data("fake".utf8)) }
    #expect(throws: ExpenseError.invalidReceipt) { try ExpenseReceipt(name: "../invoice.pdf", data: Data()) }
    #expect(throws: ExpenseError.receiptTooLarge) {
        try ExpenseReceipt(name: "too-large.png", data: Data(count: ExpenseReceipt.limit + 1))
    }
    let orphan = try Expense(money: Money(10, "INR"), date: .now, receiptID: UUID())
    #expect(throws: ExpenseError.invalidReceipt) { try LedgerSnapshot(expenses: [orphan]) }
}

@Test func expenseAttributionIsValidatedAndSurvivesReversal() throws {
    try isolatedExpenses { store, _ in
        var workspace = try InvoiceWorkspace(store: store)
        let client = try workspace.addCompany(name: "Example")
        let project = try workspace.addProject(name: "Web", companyID: client.id)
        let expense = try workspace.recordExpense(amount: "12", currency: "USD", date: .now, memo: "Server",
                                                 category: .hosting, cadence: nil, receipt: nil,
                                                 vendor: "  Example Host ", projectID: project.id)
        let loaded = try store.load()
        #expect(loaded.expenses.first?.projectID == project.id)
        #expect(loaded.expenses.first?.vendor == "Example Host")
        #expect(loaded.suggestedCategory(vendor: " example HOST") == .hosting)
        #expect(loaded.suggestedCategory(vendor: "example") == nil)
        let bytes = try store.exportData()
        #expect(try LedgerFileStore.previewBackup(bytes).version == 8)
        #expect(throws: InvoiceWorkspaceError.invalidProject) {
            try workspace.recordExpense(amount: "12", currency: "USD", date: .now, memo: "",
                                        category: nil, cadence: nil, receipt: nil, projectID: UUID())
        }
        #expect(try store.exportData() == bytes)
        try workspace.correct(.expense(expense), replacingWith: nil, reason: "Wrong project")
        let reversed = try store.load()
        #expect(reversed.expenses.isEmpty)
        #expect(reversed.suggestedCategory(vendor: "Example Host") == nil)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 8)
    }
}
