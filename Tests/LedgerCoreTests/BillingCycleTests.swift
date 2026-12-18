import Foundation
import LedgerCore
import Testing

private func sample(_ run: (inout InvoiceWorkspace, LedgerFileStore, Invoice, Calendar) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try LedgerFileStore(fileURL: directory.appendingPathComponent("sample.json"))
    var model = try InvoiceWorkspace(store: store)
    let company = try model.addCompany(name: "Example Studio")
    let project = try model.addProject(name: "Design", companyID: company.id)
    let calendar = AccountingCalendar.calendar(in: try #require(TimeZone(identifier: "Asia/Kolkata")))
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 31)))
    let info = InvoiceDetails(seller: "Example", billTo: "", terms: "On receipt", note: "")
    let draft = try model.writeDraft(projectID: project.id, total: Money(600, "USD"), lines: [],
                                     issued: start, due: start, details: info)
    let invoice = try model.issue(invoiceID: draft.id, number: "SE-100", timeZone: calendar.timeZone)
    try run(&model, store, invoice, calendar)
}

@Test func recurringMonthEndAndReplacementKeepTheOccurrence() throws {
    try sample { model, store, first, calendar in
        let proposal = try #require(model.snapshot.billingProposals(at: first.issued, calendar: calendar, business: .init(),
                                                                   repeatFrom: first.id).first)
        let copy = proposal.draft
        #expect(calendar.component(.day, from: copy.issued) == 28)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 3)
        let details = try #require(copy.details)
        let saved = try model.writeDraft(projectID: copy.projectID, total: copy.total, lines: copy.lines,
                                         issued: copy.issued, due: copy.due, details: details, billingCycle: copy.billingCycle)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 6)
        #expect(throws: LedgerStorageError.duplicateRecord) {
            try model.writeDraft(projectID: copy.projectID, total: copy.total, lines: copy.lines,
                                 issued: copy.issued, due: copy.due, details: details, billingCycle: copy.billingCycle)
        }
        let issued = try model.issue(invoiceID: saved.id, number: "SE-101", timeZone: calendar.timeZone)
        let march = try #require(store.load().billingProposals(at: first.issued, calendar: calendar, business: .init()).first)
        #expect(calendar.component(.day, from: march.draft.issued) == 31)
        let replacement = try Invoice(id: UUID(), companyID: copy.companyID, projectID: copy.projectID, total: copy.total,
                                      issued: copy.issued, due: copy.due, isDraft: true, details: details)
        #expect(throws: BillingError.invalidCorrection) {
            try model.correct(.invoice(issued), replacingWith: .invoice(replacement), reason: "Correction")
        }
        try model.correct(.invoice(issued), replacingWith: .invoice(copy), reason: "Correction")
        #expect(try store.load().billingProposals(at: first.issued, calendar: calendar, business: .init()).isEmpty)
        try model.correct(.invoice(copy), replacingWith: nil, reason: "Discard")
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 6)
    }
}

@Test func retainerOnlyProposesCurrentActiveTerm() throws {
    try sample { model, _, first, calendar in
        let end = try #require(calendar.date(byAdding: .month, value: 2, to: first.issued))
        try model.addRetainer(projectID: first.projectID, amountPerTerm: "600", currency: "USD",
                              monthsPerTerm: 1, startsAt: first.issued, endsAt: end)
        let term = try #require(model.snapshot.billingProposals(at: first.issued, calendar: calendar, business: .init()).first)
        #expect(term.possibleDuplicate)
        #expect(term.cycle.index == 0)
        #expect(try model.snapshot.billingProposals(at: end, calendar: calendar, business: .init()).isEmpty)
    }
}

@Test func followUpsUseIssuedDayAndRemainingBalance() throws {
    try sample { model, _, first, calendar in
        let utc = AccountingCalendar.calendar(in: .gmt)
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: first.due))
        try model.recordBankPayment(invoiceID: first.id, amount: "110", receivedAt: first.issued)
        #expect(try model.snapshot.followUps(at: tomorrow.addingTimeInterval(-1), calendar: utc).isEmpty)
        let item = try #require(model.snapshot.followUps(at: tomorrow, calendar: utc).first)
        #expect(item.message(calendar: utc).contains("31 Jan 2026"))
        #expect(item.balance.amount == 490)
        let file = String(decoding: item.calendarFile(on: tomorrow, calendar: calendar), as: UTF8.self)
        #expect(file.contains("DTSTART;VALUE=DATE:20260201\r\n"))
        #expect(!file.contains(item.client) && !file.contains("USD"))
        try model.recordBankPayment(invoiceID: first.id, amount: "490", receivedAt: tomorrow.addingTimeInterval(172800))
        #expect(try model.snapshot.followUps(at: tomorrow, calendar: utc).count == 1)
        #expect(try model.snapshot.followUps(at: tomorrow.addingTimeInterval(172800), calendar: utc).isEmpty)
    }
}

@Test func directoryDetailsSurviveBillingBackupsAndEdits() throws {
    try sample { model, store, first, calendar in
        let blank = try model.addCompany(name: "Other", details: ClientDetails(phone: "  "))
        let project = try model.addProject(name: "Other project", companyID: blank.id, details: ProjectDetails())
        #expect(blank.details == nil && project.details == nil)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 3)

        let contact = ClientDetails(contactName: " Ada ", email: "a@example.com", phone: "123", billingAddress: "A\nB")
        let work = ProjectDetails(scope: "Design", reference: " P1 ", notes: "Review")
        try model.updateCompanyDetails(id: first.companyID, details: contact)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 7)
        try model.updateProjectDetails(id: first.projectID, details: work)

        let proposal = try #require(model.snapshot.billingProposals(at: first.issued, calendar: calendar, business: .init(),
                                                                   repeatFrom: first.id).first)
        let copy = proposal.draft
        let details = try #require(copy.details)
        _ = try model.writeDraft(projectID: copy.projectID, total: copy.total, lines: copy.lines,
                                 issued: copy.issued, due: copy.due, details: details, billingCycle: copy.billingCycle)
        let saved = try store.exportData()
        #expect(try LedgerFileStore.previewBackup(saved).version == 7)
        let loaded = try InvoiceWorkspace(store: store).snapshot
        #expect(loaded.companies.first?.details == contact)
        #expect(loaded.projects.first?.details == work)
        #expect(contact.contactName == "Ada" && work.reference == "P1")
        #expect(loaded.projects.first?.companyID == first.companyID)
        #expect(loaded.invoices.last?.billingCycle != nil)

        var json = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        json["version"] = 6
        let downgraded = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: BillingError.invalidCorrection) { try LedgerFileStore.previewBackup(downgraded) }
        try model.updateCompanyDetails(id: first.companyID, details: nil)
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 7)
        try model.updateProjectDetails(id: first.projectID, details: ProjectDetails(notes: " "))
        #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 6)
    }
}

@Test func directoryOnlyLedgerRestoresWithoutBillingRecords() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try LedgerFileStore(fileURL: folder.appendingPathComponent("directory.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let client = try workspace.addCompany(name: "Studio", details: ClientDetails(phone: "+1 555 0100"))
    let project = try workspace.addProject(name: "Site", companyID: client.id, details: ProjectDetails(scope: "Design"))
    let saved = try InvoiceWorkspace(store: store).snapshot
    #expect(saved.companies.first?.details?.phone == "+1 555 0100")
    #expect(saved.projects.first?.details?.scope == "Design")
    #expect(saved.projects.first?.id == project.id)
    #expect(saved.invoices.isEmpty)
    #expect(try LedgerFileStore.previewBackup(store.exportData()).version == 7)
}
