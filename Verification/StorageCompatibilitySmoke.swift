import Foundation

/// This fixture also compiles against the pre-itemization ledger. It uses only
/// the old public API so the actual historical reader validates the boundary.
@main struct StorageCompatibilitySmoke {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 3)
        let file = URL(fileURLWithPath: args[2])
        let store = try LedgerFileStore(fileURL: file)
        switch args[1] {
        case "write-legacy":
            let date = Date(timeIntervalSinceReferenceDate: 10_000)
            let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                                      total: Money(Decimal(string: "200.125")!, "USD"), issued: date, due: date)
            try store.save(LedgerSnapshot(invoices: [invoice]))
        case "accept-v1", "accept-v2":
            let before = try Data(contentsOf: file)
            let doc = try JSONSerialization.jsonObject(with: before) as! [String: Any]
            precondition(doc["version"] as? Int == (args[1] == "accept-v1" ? 1 : 2))
            let record = try store.load().invoices[0]
            precondition(record.total.decimalText == (args[1] == "accept-v1" ? "200.125" : "200.1234567890123456"))
            let after = try Data(contentsOf: file)
            precondition(before == after)
            print("Opened \(args[1]) without rewriting its bytes.")
        case "reject-v2", "reject-v3", "reject-v4":
            let expected = args[1] == "reject-v2" ? 2 : (args[1] == "reject-v3" ? 3 : 4)
            let before = try Data(contentsOf: file)
            do {
                _ = try store.load()
                preconditionFailure("An old reader opened the newer ledger")
            } catch LedgerStorageError.unsupportedVersion(let version) where version == expected {}
            do {
                try store.save(LedgerSnapshot())
                preconditionFailure("An old writer overwrote the newer ledger")
            } catch LedgerStorageError.unsupportedVersion(let version) where version == expected {}
            let after = try Data(contentsOf: file)
            precondition(before == after)
            print("Historical build rejected both open and save. Newer ledger bytes are unchanged.")
        default:
            preconditionFailure("Unknown compatibility fixture mode")
        }
    }
}
