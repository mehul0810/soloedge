import Foundation
import LedgerCore
import Testing

@Test func summaryExportsOnlyDeterministicReviewableCurrencyAggregates() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: directory) }
    let filename = "PRIVATE_LEDGER_FILENAME.soloedge.json"
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent(filename))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "PRIVATE_COMPANY_9B")
    let project = try workspace.addProject(name: "PRIVATE_PROJECT_8A", companyID: company.id)
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let april = try #require(calendar.date(from: DateComponents(year: 2027, month: 4, day: 1)))
    let priorDay = try #require(calendar.date(byAdding: .day, value: -1, to: april))
    let due = try #require(calendar.date(byAdding: .day, value: 30, to: april))
    let inr = try workspace.addDraft(projectID: project.id, amount: "1500.050125", currency: "INR",
                                     issued: april, due: due)
    let usd = try workspace.addDraft(projectID: project.id, amount: "100.05", currency: "USD",
                                     issued: april, due: due)
    try workspace.markIssued(invoiceID: inr.id)
    try workspace.markIssued(invoiceID: usd.id)
    let direct = try workspace.recordBankPayment(invoiceID: inr.id, amount: "500.05", receivedAt: april)
    let platform = try workspace.recordPlatformPayment(invoiceID: usd.id, platform: "PRIVATE_PLATFORM_332",
                                                       account: "PRIVATE_ACCOUNT_152", reference: "PRIVATE_REFERENCE_33",
                                                       gross: "37.250125", fee: "0.250125", receivedAt: april)
    let expense = try workspace.recordExpense(amount: "50.05", currency: "INR", date: april,
                                               memo: "PRIVATE_EXPENSE_NOTE_442")
    try workspace.recordExpense(amount: "400", currency: "INR", date: priorDay)
    let retainer = try workspace.addRetainer(projectID: project.id, amountPerTerm: "1200", currency: "USD",
                                             monthsPerTerm: 12, startsAt: april)

    let original = try Data(contentsOf: store.fileURL)
    let result = try ShareableBusinessSummary.json(from: workspace.snapshot, period: .quarter,
                                                   containing: april, timeZone: zone)
    let reopened = try InvoiceWorkspace(store: store).snapshot
    let repeated = try ShareableBusinessSummary.json(from: reopened, period: .quarter, containing: april, timeZone: zone)
    #expect(result == repeated)
    #expect(try Data(contentsOf: store.fileURL) == original)
    #expect(try files.contentsOfDirectory(atPath: directory.path) == [filename])

    let readable = try #require(String(data: result, encoding: .utf8))
    #expect(!readable.contains("PRIVATE_"))
    for identifier in [company.id, project.id, inr.id, usd.id, expense.id, retainer.id] {
        #expect(!readable.contains(identifier.uuidString))
    }
    #expect(!readable.contains(direct.reference.externalID))
    #expect(!readable.contains(platform.reference.externalID))
    #expect(!readable.contains(filename))
    let document = try #require(JSONSerialization.jsonObject(with: result) as? [String: Any])
    #expect(Set(document.keys) == [
        "version", "format", "period", "startInclusive", "endExclusive", "fiscalYearStartMonth",
        "closingMonthlyRecurringRevenueAvailable", "currencies", "interpretation"
    ])
    #expect(document["period"] as? String == "quarter")
    #expect(document["startInclusive"] as? String == "2027-04-01")
    #expect(document["endExclusive"] as? String == "2027-07-01")
    #expect(document["fiscalYearStartMonth"] as? Int == 4)
    #expect(document["closingMonthlyRecurringRevenueAvailable"] as? Bool == true)
    let rows = try #require(document["currencies"] as? [[String: String]])
    #expect(rows.map { $0["currency"] } == ["INR", "USD"])
    #expect(rows[0]["billed"] == "1500.050125")
    #expect(rows[0]["collected"] == "500.05")
    #expect(rows[0]["netBankCash"] == "450")
    #expect(rows[1]["collected"] == "37.250125")
    #expect(rows[1]["platformFees"] == "0.250125")
    #expect(rows[1]["pendingPlatformProceedsAtClose"] == "37")
    #expect(rows[1]["bankDeposits"] == "0" && rows[1]["netBankCash"] == "0")
    #expect(rows[1]["closingMonthlyRecurringRevenue"] == "100")
}

@Test func summaryDoesNotRepresentUntrackedRecurringRevenueAsZero() throws {
    let empty = try LedgerSnapshot()
    let zone = TimeZone(secondsFromGMT: 0)!
    let date = Date(timeIntervalSince1970: 1_792_012_800)
    let data = try ShareableBusinessSummary.json(from: empty, period: .month, containing: date, timeZone: zone)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["closingMonthlyRecurringRevenueAvailable"] as? Bool == false)
    #expect((object["currencies"] as? [Any])?.isEmpty == true)
    #expect(object["fiscalYearStartMonth"] == nil)
}
