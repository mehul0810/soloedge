import Foundation

@main struct DemoLedger {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.isEmpty || arguments == ["--empty"] else { throw LedgerLaunchError.invalidArguments }
        // Never accept a source or destination path from the caller.
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("soloedge-demo-\(UUID().uuidString)",
                                                                       isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        let marker = directory.appendingPathComponent(".soloedge-disposable-demo")
        guard files.createFile(atPath: marker.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
            throw LedgerLaunchError.unsafeDemoDirectory
        }
        let location = try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", directory.path],
                                                         applicationSupport: { throw LedgerLaunchError.invalidArguments })
        if arguments.isEmpty {
            let store = try LedgerFileStore(fileURL: location.fileURL)
            try seed(into: store, directory: directory)
        }
        print(directory.path)
    }

    private static func seed(into store: LedgerFileStore, directory: URL) throws {
        var model = try InvoiceWorkspace(store: store)
        let company = try model.addCompany(name: "Fictional Design Studio")
        let project = try model.addProject(name: "Example Site Refresh", companyID: company.id)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        func day(_ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: 2027, month: month, day: day))!
        }
        let april = day(4, 1), due = day(4, 30)
        let direct = try model.addDraft(projectID: project.id, amount: "1250.50", currency: "INR",
                                        issued: april, due: due)
        let platform = try model.addDraft(projectID: project.id, amount: "500", currency: "USD",
                                          issued: april, due: due)
        try model.markIssued(invoiceID: direct.id)
        try model.markIssued(invoiceID: platform.id)
        try model.recordExpense(amount: "55.05", currency: "INR", date: day(4, 3), memo: "Example stationery")
        try model.addRetainer(projectID: project.id, amountPerTerm: "1200", currency: "USD",
                              monthsPerTerm: 12, startsAt: april)
        let notes = try InvoiceLine(description: "Fictional discovery", amount: Money(exactText: "80.10", currency: "USD"))
        let build = try InvoiceLine(description: "Fictional implementation", amount: Money(exactText: "120.20", currency: "USD"))
        try model.addDraft(projectID: project.id, lines: [notes, build], issued: april, due: due)

        let csv = """
        \(PaymentCSV.header)
        direct,Example Bank,Checking,bank-april,\(direct.id),250.50,,INR,2027-04-03
        platform,Example Processor,Primary,receipt-april-a,\(platform.id),100.25,2.05,USD,2027-04-04
        platform,Example Processor,Primary,receipt-april-b,\(platform.id),200.25,3.45,USD,2027-04-05
        """
        let invalid = csv + "\nplatform,Example Processor,Primary,invalid-currency,\(platform.id),1,,INR,2027-04-05"
        try savePrivate(csv, named: "demo-payments.csv", in: directory)
        try savePrivate(invalid, named: "demo-payments-invalid.csv", in: directory)
    }

    private static func savePrivate(_ csv: String, named name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(csv.utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw LedgerLaunchError.unsafeDemoDirectory
        }
    }
}
