import Foundation
import LedgerCore
import Testing

private func mapped(_ csv: String) throws -> MappedStatement {
    try MappedStatement(Data(csv.utf8))
}

@Test func mappedCommercePaymentsKeepOriginalReferencesAndExcludeOnlySelectedStatuses() throws {
    let statement = try mapped("\u{FEFF}Order Status,Order Total,Date Paid,Transaction ID,Processing Fee,Order Currency,Note\r\n" +
        "completed,100.25,2026-02-03 10:45:17,\"txn,1\",-2.50,usd,\"Paid, confirmed\"\r\n" +
        "refunded,-18.99,2026-02-02 12:00:00,refund,0,USD,\r\n" +
        "pending,,,,,USD,")
    #expect(statement.rowCount == 3)
    #expect(statement.values(in: 0) == ["completed", "pending", "refunded"])
    var mapping = statement.suggested
    mapping.dateFormat = .timestamp
    mapping.negativeFees = true
    let zone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    #expect(throws: StatementMappingError.self) {
        try statement.batch(mapping: mapping, provider: .woocommerce, account: "Shop", zone: zone)
    }
    mapping.includedStatuses = ["completed"]
    let result = try statement.batch(mapping: mapping, provider: .woocommerce, account: "Shop", zone: zone)
    #expect(result.skipped == 2)
    #expect(result.provider == .woocommerce)
    #expect(result.account == "Shop")
    #expect(result.payments.count == 1)
    let payment = try #require(result.payments.first)
    #expect(payment.reference == "txn,1")
    #expect(payment.gross.decimalText == "100.25")
    #expect(payment.gross.currency == "USD")
    #expect(payment.fee?.decimalText == "2.5")
    let instant = try Date.ISO8601FormatStyle().parse("2026-02-03T05:15:17Z")
    #expect(payment.received == instant)
}

@Test func mappedCustomFieldsReachTheExistingMatchAndPreviewChecks() throws {
    let statement = try mapped("Sale,Posted,Value,Cost\nA,03/04/2026,100,0.00\nB,03/04/2026,100,1\nB,03/04/2026,100,1")
    var mapping = StatementMapping()
    mapping.reference = 0
    mapping.received = 1
    mapping.gross = 2
    mapping.fee = 3
    mapping.currencyCode = "USD"
    mapping.dateFormat = .dmy
    let result = try statement.batch(mapping: mapping, provider: .freemius, account: "Sample", zone: .gmt)
    let day = try Date.ISO8601FormatStyle().parse("2026-04-03T00:00:00Z")
    #expect(result.payments.first?.received == day)
    #expect(result.payments.first?.fee == nil)
    #expect(result.skipped == 0)
    let invoice = try Invoice(id: UUID(), companyID: UUID(), projectID: UUID(),
                              total: Money(100, "USD"), issued: day, due: day)
    let snapshot = try LedgerSnapshot(invoices: [invoice])
    #expect(try result.matches(in: snapshot, zone: .gmt) == [.suggested(invoice.id), .conflict, .conflict])
    let preview = try result.preview(selected: [0: invoice.id], in: snapshot, zone: .gmt)
    #expect(preview.readyCount == 1)
    #expect(preview.rows.first?.receipt?.reference.source.platform == "Freemius")
    #expect(throws: PaymentCSVError.invalidRows) {
        try result.preview(selected: [1: invoice.id], in: snapshot, zone: .gmt)
    }
    mapping.dateFormat = .mdy
    let march = try statement.batch(mapping: mapping, provider: .freemius, account: "Sample", zone: .gmt)
    let marchDate = try Date.ISO8601FormatStyle().parse("2026-03-04T00:00:00Z")
    #expect(march.payments.first?.received == marchDate)
}

@Test func mappedDatesNeverGuessTheAccountingDayOrAcceptPartialValues() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    func read(_ value: String, as format: StatementDateFormat) throws -> Date? {
        let file = try mapped("reference,gross,currency,date\nA,1,USD," + value)
        var mapping = file.suggested
        mapping.dateFormat = format
        return try file.batch(mapping: mapping, provider: .stripe, account: "Example", zone: zone).payments.first?.received
    }
    let midnight = try Date.ISO8601FormatStyle().parse("2026-07-04T04:00:00Z")
    #expect(try read("2026-07-04", as: .ymd) == midnight)
    #expect(try read("2026-07-04T09:30:00+05:30", as: .iso8601) == midnight)
    #expect(try read("2026-07-04T04:00:00.000Z", as: .iso8601) == midnight)
    for value in ["2026-02-29", "2026-07-04 13:15:00", "04/07/2026"] {
        #expect(throws: StatementMappingError.self) { try read(value, as: .ymd) }
    }
    for value in ["2026-03-08 02:15:00", "2026-11-01 01:30:00", "2026-01-01 24:00:00"] {
        #expect(throws: StatementMappingError.self) { try read(value, as: .timestamp) }
    }
    for value in ["2026-02-30T00:00:00Z", "2026-01-01T12:00:00", "2026-01-01T12:00:00Z text"] {
        #expect(throws: StatementMappingError.self) { try read(value, as: .iso8601) }
    }
}

@Test func mappedStatementsFailAsAWholeOnBadIncludedRecords() throws {
    let header = "reference,gross,fee,currency,date,status\nA,20,0,USD,2026-01-01,paid\n"
    for row in ["B,-20,0,USD", "B,0,0,USD", "B,20,21,USD", "B,20,-1,USD", "B,20,1,",
                "B,20,1,BADCODE", "B,\"1,500\",1,USD", ",20,1,USD", "B,20,1e-3,USD"] {
        let file = try mapped(header + row + ",2026-01-01,paid")
        var mapping = file.suggested
        mapping.includedStatuses = ["paid"]
        do {
            _ = try file.batch(mapping: mapping, provider: .paypal, account: "Sample", zone: .gmt)
            Issue.record("Invalid record accepted")
        } catch let error as StatementMappingError {
            guard case .record(3, _) = error else { Issue.record("Missing invalid record number"); continue }
        }
    }
    let file = try mapped(header + "B,10,1,USD,2026-01-01,paid")
    var mapping = file.suggested
    mapping.includedStatuses = ["paid"]
    mapping.negativeFees = true
    #expect(throws: StatementMappingError.self) {
        try file.batch(mapping: mapping, provider: .paypal, account: "Sample", zone: .gmt)
    }
    mapping.negativeFees = false
    for badIndex in [0, -1, 8] {
        mapping.gross = badIndex
        #expect(throws: StatementMappingError.self) {
            try file.batch(mapping: mapping, provider: .paypal, account: "Sample", zone: .gmt)
        }
    }
}

@Test func mappedFilesPreserveCsvSafetyLimitsAndAvoidAmbiguousSuggestions() throws {
    for file in ["", "reference,gross", "id,ID\n1,2", "id,\n1,2", "id,gross\n1", "id,gross\n\"A,10",
                 "id,gross\n" + String(repeating: "A,1\n", count: PaymentCSV.maxRows + 1)] {
        #expect(throws: StatementMappingError.self) { try mapped(file) }
    }
    #expect(throws: StatementMappingError.self) { try MappedStatement(Data([0xFF])) }
    #expect(throws: StatementMappingError.self) { try MappedStatement(Data(count: PaymentCSV.maxBytes + 1)) }
    let statement = try mapped("Transaction ID,Payment ID,Gross,Total,Date\nA,B,10,15,2026-01-01")
    #expect(statement.suggested.reference == nil)
    #expect(statement.suggested.gross == nil)
}

@Test func mappedStatusesCannotSilentlyExcludeMissingValuesOrUseAStaleFilter() throws {
    let statement = try mapped("reference,amount,currency,date,status\nA,10,USD,2026-05-06,paid\nB,15,USD,2026-05-07,")
    var mapping = statement.suggested
    for filter in [["paid"], ["complete"], ["paid", "complete"]] {
        mapping.includedStatuses = Set(filter)
        #expect(throws: StatementMappingError.self) {
            try statement.batch(mapping: mapping, provider: .wise, account: "Sample", zone: .gmt)
        }
    }
    mapping.status = nil
    #expect(throws: StatementMappingError.self) {
        try statement.batch(mapping: mapping, provider: .wise, account: "Sample", zone: .gmt)
    }
    mapping.includedStatuses = []
    let all = try statement.batch(mapping: mapping, provider: .wise, account: "Sample", zone: .gmt)
    #expect(all.payments.count == 2)
    #expect(all.skipped == 0)
}

@Test func mappedBlankFeesRequireExplicitConfirmationOnlyForIncludedRecords() throws {
    let header = "reference,gross,currency,date,fee,status\n"
    let excluded = "B,10,USD,2026-01-01,,pending"
    for blank in ["", "  "] {
        let file = try mapped(header + "A,10,USD,2026-01-01,\(blank),paid\n" + excluded)
        var mapping = file.suggested
        mapping.includedStatuses = ["paid"]
        #expect(!mapping.allowBlankFees)
        #expect(throws: StatementMappingError.self) {
            try file.batch(mapping: mapping, provider: .freemius, account: "Sample", zone: .gmt)
        }
        mapping.allowBlankFees = true
        let accepted = try file.batch(mapping: mapping, provider: .freemius, account: "Sample", zone: .gmt)
        #expect(accepted.payments.count == 1)
        #expect(accepted.payments.first?.fee == nil)
        #expect(accepted.skipped == 1)
    }
    let file = try mapped(header + "A,10,USD,2026-01-01,0,paid\n" + excluded)
    var mapping = file.suggested
    mapping.includedStatuses = ["paid"]
    #expect(try file.batch(mapping: mapping, provider: .freemius, account: "Sample", zone: .gmt).skipped == 1)
}

@Test func mappedStatusExclusionsCannotHideConflictingPaymentReferences() throws {
    let header = "reference,gross,currency,date,status\n"
    let paid = "txn,10,USD,2026-05-01,paid"
    for excluded in ["txn,-10,USD,2026-05-02,refunded", " txn ,10,USD,2026-05-01,pending"] {
        for rows in [[paid, excluded], [excluded, paid]] {
            let file = try mapped(header + rows.joined(separator: "\n"))
            var mapping = file.suggested
            mapping.includedStatuses = ["paid"]
            do {
                _ = try file.batch(mapping: mapping, provider: .woocommerce, account: "Shop", zone: .gmt)
                Issue.record("Shared payment reference escaped the status filter")
            } catch let error as StatementMappingError {
                guard case .record(3, let reason) = error else { Issue.record("Missing second record number"); continue }
                #expect(reason.contains("Record 2"))
                #expect(reason.contains("reference"))
            }
        }
    }
}

@Test func mappedPickerLimitsRejectOversizedHeadersAndNeverTruncateStatuses() throws {
    func wide(_ count: Int) -> String {
        (0..<count).map { "field\($0)" }.joined(separator: ",") + "\n" + String(repeating: "x,", count: count - 1) + "x"
    }
    #expect(try mapped(wide(128)).headers.count == 128)
    #expect(throws: StatementMappingError.self) { try mapped(wide(129)) }
    let label = String(repeating: "é", count: 64)
    #expect(try mapped(label + ",date\nx,y").headers.first == label)
    #expect(throws: StatementMappingError.self) { try mapped(label + "x,date\nx,y") }

    func file(_ statuses: [String]) throws -> MappedStatement {
        try mapped("status,reference,gross,currency,date\n" + statuses.enumerated().map {
            "\($0.element),A\($0.offset),10,USD,2026-05-01"
        }.joined(separator: "\n"))
    }
    let labels = (1...63).map { "state\($0)" } + [String(repeating: "x", count: 96)]
    #expect(try file(labels).values(in: 0).count == 64)
    for statuses in [labels + ["paid"], ["paid", String(repeating: "x", count: 97)], ["paid", "ab\tcd"]] {
        let statement = try file(statuses)
        #expect(statement.values(in: 0).isEmpty)
        var mapping = statement.suggested
        mapping.includedStatuses = ["paid"]
        #expect(throws: StatementMappingError.self) {
            try statement.batch(mapping: mapping, provider: .stripe, account: "Sample", zone: .gmt)
        }
    }
}
