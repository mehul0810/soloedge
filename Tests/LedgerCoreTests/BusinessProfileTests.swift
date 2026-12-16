import Foundation
import LedgerCore
import Testing

@Test func portableProfileDefaultsArePrivateAndStaleChangesFail() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let initial = try BusinessProfile.load(in: folder)
    var draft = initial
    draft.name = "  Fictional Studio  "
    draft.series = "web"
    draft.currency = "usd"
    draft.terms = "Net 30"
    let saved = try draft.save(in: folder, replacing: initial)
    #expect(saved.currency == "USD")
    #expect(saved.name == "Fictional Studio")
    #expect(try saved.nextNumber(in: LedgerSnapshot()) == "WEB-0001")
    let file = folder.appendingPathComponent("business.json")
    let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attrs[.posixPermissions] as? Int == 0o600)
    #expect(throws: BusinessProfileError.changed) { try draft.save(in: folder, replacing: initial) }
    #expect(try BusinessProfile.load(in: folder) == saved)
    draft.gstin = "invalid"
    #expect(throws: BusinessProfileError.taxID) { try draft.save(in: folder, replacing: saved) }
    #expect(try BusinessProfile.load(in: folder) == saved)
}

@Test func portableCalendarAndTableSettingsRejectUnknownValues() throws {
    var prefs = PortableSettings(zone: "Asia/Kolkata", fiscalMonth: 4, invoiceStatus: "Draft", invoiceSort: "client")
    #expect(try PortableSettings.decode(prefs.encoded()) == prefs)
    prefs.fiscalMonth = 12
    #expect(throws: (any Error).self) { try prefs.encoded() }
    prefs.fiscalMonth = 1
    prefs.zone = "Invalid/Zone"
    #expect(throws: (any Error).self) { try prefs.encoded() }
}

@Test func logoIsBoundedAndTravelsWithTheSavedInvoice() throws {
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
    let logo = try InvoiceLogo.thumbnail(png)
    #expect(logo.count <= 16384)
    #expect(throws: BusinessProfileError.logo) { try InvoiceLogo.thumbnail(Data("not an image".utf8)) }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try LedgerFileStore(fileURL: dir.appendingPathComponent("test.json"))
    var workspace = try InvoiceWorkspace(store: store)
    let client = try workspace.addCompany(name: "Example")
    let project = try workspace.addProject(name: "Design", companyID: client.id)
    let details = InvoiceDetails(seller: "Example", billTo: "Test", terms: "Net 30", note: "", logo: logo)
    let date = Date.now
    let draft = try workspace.writeDraft(projectID: project.id, total: Money(40, "USD"), lines: [],
                                         issued: date, due: date, details: details)
    let saved = try workspace.issue(invoiceID: draft.id, number: "TEST-0001")
    #expect(try LedgerFileStore.previewBackup(Data(contentsOf: store.fileURL)).version == 5)
    let reopened = try store.load()
    #expect(reopened.invoices[0].details?.logo == logo)
    #expect(try InvoicePDF.renderFinal(invoiceID: saved.id, in: reopened, timeZone: .gmt).starts(with: Data("%PDF".utf8)))
}
