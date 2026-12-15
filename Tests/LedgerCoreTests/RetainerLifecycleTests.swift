import Foundation
import LedgerCore
import Testing

@Test func renewalCalendarClampsWithoutDriftingAndHonorsExclusiveEnd() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let calendar = AccountingCalendar.calendar(in: zone)
    func date(_ month: Int, _ day: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2028, month: month, day: day)))
    }
    let january = try date(1, 31), february = try date(2, 29), march = try date(3, 31), april = try date(4, 30)
    let term = try Retainer(id: UUID(), amountPerTerm: Money(30, "USD"), monthsPerTerm: 1,
                            startsAt: january, endsAt: april)
    #expect(term.status(at: january.addingTimeInterval(-1)) == .scheduled)
    #expect(term.status(at: january) == .active)
    #expect(term.nextTermDate(onOrAfter: january, calendar: calendar) == february)
    #expect(term.nextTermDate(onOrAfter: february, calendar: calendar) == february)
    #expect(term.nextTermDate(onOrAfter: february.addingTimeInterval(1), calendar: calendar) == march)
    #expect(term.nextTermDate(onOrAfter: march.addingTimeInterval(1), calendar: calendar) == nil)
    #expect(term.status(at: april) == .ended)
}

@Test func renewAndEndRetainersPreservePriorMRRAndRejectDuplicateTerms() throws {
    let files = FileManager.default
    let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: folder) }
    let store = try LedgerFileStore(fileURL: folder.appendingPathComponent("terms.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let company = try workspace.addCompany(name: "Example")
    let project = try workspace.addProject(name: "Retained", companyID: company.id)
    let start = Date(timeIntervalSince1970: 0)
    let cut = start.addingTimeInterval(31 * 86400)
    let end = cut.addingTimeInterval(28 * 86400)
    let first = try workspace.addRetainer(projectID: project.id, amountPerTerm: "100", currency: "USD",
                                          monthsPerTerm: 1, startsAt: start)
    let rate = try Money(450, "USD")
    var stale = workspace
    let renew = RetainerChange.renew(first, effective: cut, amount: rate, months: 3, firstInactive: nil)
    try workspace.applyRetainerChange(renew)
    let after = try Data(contentsOf: store.fileURL)
    #expect(throws: LedgerStorageError.staleWorkspace) { try stale.applyRetainerChange(renew) }
    #expect(stale.snapshot.retainers == [first])
    let reopened = try store.load()
    #expect(reopened.retainers.count == 2 && reopened.corrections.count == 1)
    #expect(reopened.invoices.isEmpty && reopened.receipts.isEmpty)
    let prior = try #require(reopened.retainers.first)
    let second = try #require(reopened.retainers.last)
    #expect(prior.endsAt == cut && second.startsAt == cut)
    #expect(throws: RetainerChangeError.overlappingTerm) {
        try workspace.applyRetainerChange(.renew(prior, effective: cut, amount: rate, months: 3, firstInactive: nil))
    }
    #expect(throws: RetainerChangeError.invalidBoundary) {
        try workspace.applyRetainerChange(.end(second, firstInactive: cut))
    }
    #expect(try Data(contentsOf: store.fileURL) == after)
    try workspace.applyRetainerChange(.end(second, firstInactive: end))
    let ledger = try store.load().reconciledLedger()
    #expect(try ledger.report(DateInterval(start: start, end: cut)).closingMRR == ["USD": 100])
    #expect(try ledger.report(DateInterval(start: cut, end: end)).closingMRR == ["USD": 150])
    #expect(try ledger.report(DateInterval(start: end, duration: 1)).closingMRR.isEmpty)
    let ended = try #require(workspace.snapshot.retainers.last)
    try workspace.applyRetainerChange(.renew(ended, effective: end, amount: rate, months: 1, firstInactive: nil))
    let renewed = try store.load()
    #expect(renewed.retainers.count == 3 && renewed.corrections.count == 2)
    #expect(try renewed.reconciledLedger().report(DateInterval(start: end, duration: 1)).closingMRR == ["USD": 450])
}
