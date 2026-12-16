import Foundation
import LedgerCore
import Testing

@Test func receiptFieldsAreConservativeAndUseAccountingDates() throws {
    let calendar = AccountingCalendar.calendar(in: .gmt)
    let fields = ReceiptSuggestions(lines: [
        "Tax Invoice", "Example Software", "Due date 05/01/2027", "Invoice date 16/12/2026",
        "Subtotal 1,00,000.00", "CGST 9% 9,000.00", "SGST 9% 9,000.00", "Grand total ₹1,18,000.00"
    ], calendar: calendar)
    #expect(fields.merchant == "Example Software")
    #expect(fields.date == calendar.date(from: DateComponents(year: 2026, month: 12, day: 16)))
    #expect(fields.category == .software)
    #expect(fields.amount == "118000")
    #expect(fields.currency == "INR")
    #expect(fields.includedGST == "18000")
    let ambiguous = ReceiptSuggestions(lines: ["Date 31/02/2026", "TOTAL USD 25", "Total INR 300", "GST 12"], calendar: calendar)
    #expect(ambiguous.date == nil)
    #expect(ambiguous.amount == nil)
    #expect(ambiguous.currency == nil)
    #expect(ambiguous.includedGST == nil)
    for text in ["TOTAL €100,50", "SUB TOTAL 400", "TOTAL - ₹30", "TOTAL GST 5%", "TOTAL 100 ITEMS"] {
        #expect(ReceiptSuggestions(lines: [text], calendar: calendar).amount == nil)
    }
    let mixed = ReceiptSuggestions(lines: ["GST 9", "CGST 9", "SGST 9", "TOTAL INR 118"], calendar: calendar)
    #expect(mixed.includedGST == nil)
    let fractional = ReceiptSuggestions(lines: ["IGST 18% 18.09", "Amount paid INR 118.59"], calendar: calendar)
    #expect(fractional.includedGST == "18.09")
    #expect(ReceiptSuggestions.category(for: "Adventure") == nil)
    #expect(ReceiptSuggestions.category(for: "Annual domain renewals") == .hosting)
}

@Test func duplicateWarningsUseReceiptBytesOrSameLocalDayAndCurrency() throws {
    let calendar = AccountingCalendar.calendar(in: .gmt)
    let day = Date(timeIntervalSince1970: 86400)
    let data = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
    let receipt = try ExpenseReceipt(name: "example.png", data: data)
    let copy = try ExpenseReceipt(name: "renamed.png", data: data)
    let amount = try Money(10, "INR")
    let item = Expense(money: amount, date: day, receiptID: receipt.id)
    let snapshot = try LedgerSnapshot(expenses: [item], expenseReceipts: [receipt])
    #expect(snapshot.possibleDuplicateExpense(receipt: copy, amount: nil, date: day, calendar: calendar) == .sameFile)
    #expect(snapshot.possibleDuplicateExpense(receipt: nil, amount: amount, date: day.addingTimeInterval(900), calendar: calendar) == .sameAmountAndDay)
    #expect(snapshot.possibleDuplicateExpense(receipt: nil, amount: amount, date: day.addingTimeInterval(-1), calendar: calendar) == nil)
    let foreign = try Money(10, "USD")
    #expect(snapshot.possibleDuplicateExpense(receipt: nil, amount: foreign, date: day, calendar: calendar) == nil)
}

@Test func softwareEstimatesUseLatestActiveRatesByCurrency() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let calendar = AccountingCalendar.calendar(in: .gmt)
    var workspace = try InvoiceWorkspace(store: LedgerFileStore(fileURL: directory.appendingPathComponent("ledger.json")))
    let day = Date(timeIntervalSince1970: 86400)
    let initial = try workspace.recordExpense(amount: "10", currency: "USD", date: day, memo: "Software",
                                             category: .software, cadence: .monthly, receipt: nil)
    let next = try #require(initial.schedule?.nextDate(in: calendar))
    try workspace.recordExpense(amount: "12.50", currency: "USD", date: next, memo: "Software",
                                category: .software, cadence: .monthly, receipt: nil, repeating: initial)
    try workspace.recordExpense(amount: "5", currency: "USD", date: day, memo: "Software",
                                category: .software, cadence: .quarterly, receipt: nil)
    try workspace.recordExpense(amount: "1299", currency: "INR", date: day, memo: "Software",
                                category: .software, cadence: .yearly, receipt: nil)
    try workspace.recordExpense(amount: "2", currency: "USD", date: day, memo: "Domain",
                                category: .hosting, cadence: .monthly, receipt: nil)
    var plan = ExpenseSchedule(anchor: day, cadence: .monthly)
    plan.stopped = true
    let paused = Expense(money: try Money(20, "USD"), date: day, category: .software, schedule: plan)
    let oneTime = Expense(money: try Money(99, "USD"), date: day, category: .software)
    let snapshot = try LedgerSnapshot(expenses: workspace.snapshot.expenses + [paused, oneTime])
    #expect(snapshot.softwareSubscriptions.count == 4)
    #expect(try snapshot.annualSoftwareCommitments(in: calendar) == ["USD": 170, "INR": 1299])
    #expect(snapshot.expenses.count == 7)
}
