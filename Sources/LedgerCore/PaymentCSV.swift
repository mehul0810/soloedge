import Foundation

public enum PaymentCSVError: Error, Equatable {
    case tooLarge
    case invalidEncoding
    case invalidHeader
    case invalidCSV
    case tooManyRows
    case invalidRows
    case stalePreview
}

/// Import plans can be produced only by validation. Previewing never writes.
public struct PaymentImportPreview {
    public enum Status: Equatable {
        case ready, duplicate, invalid(String)
    }

    public struct Row: Identifiable {
        public let id: Int
        public let status: Status
        public let receipt: ClientReceipt?
    }

    /// Row numbers whose amount, invoice and accounting day match another receipt.
    public let possibleDuplicates: Set<Int>
    public let rows: [Row]
    let originalReceipts: [ClientReceipt]
    var additions: [ClientReceipt] {
        rows.compactMap { $0.status == .ready ? $0.receipt : nil }
    }

    public var readyCount: Int { rows.count { $0.status == .ready } }
    public var hasErrors: Bool { rows.contains { if case .invalid = $0.status { true } else { false } } }
}

public enum PaymentCSV {
    public static let header = "kind,platform,account,reference,invoice_id,gross,fee,currency,received_on"
    public static let maxBytes = 1_048_576
    public static let maxRows = 1_000

    public static func preview(_ data: Data, in snapshot: LedgerSnapshot,
                               timeZone: TimeZone) throws -> PaymentImportPreview {
        try preview(data, in: snapshot, timeZone: timeZone, instants: nil)
    }

    /// Provider reports may supply the exact timestamp. The normalized CSV
    /// date must agree in the active accounting zone.
    static func preview(_ data: Data, in snapshot: LedgerSnapshot,
                        timeZone: TimeZone, instants: [Date]?) throws -> PaymentImportPreview {
        guard data.count <= maxBytes else { throw PaymentCSVError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw PaymentCSVError.invalidEncoding }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let records = try records(in: text)
        guard records.first == header.split(separator: ",").map(String.init) else { throw PaymentCSVError.invalidHeader }
        if let instants, records.count != instants.count + 1 { throw PaymentCSVError.invalidRows }
        let invoices = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0) })
        var known = Dictionary(uniqueKeysWithValues: snapshot.receipts.map { ($0.reference, $0) })
        var paid = try snapshot.receipts.reduce(into: [UUID: Decimal]()) {
            try $0[$1.invoiceID, default: 0].accumulate($1.gross.amount)
        }
        struct Match: Hashable {
            let invoice: UUID
            let day: Date
            let amount: Decimal
        }
        let calendar = AccountingCalendar.calendar(in: timeZone)
        func match(_ receipt: ClientReceipt) -> Match {
            Match(invoice: receipt.invoiceID, day: calendar.startOfDay(for: receipt.receivedAt),
                  amount: receipt.gross.amount)
        }
        var gateway = GatewayReferences(snapshot)
        let reversed = snapshot.reversedPayments
        var seen = Set(snapshot.receipts.map(match))
        var possibleDuplicates = Set<Int>()
        var rows: [PaymentImportPreview.Row] = []
        for (index, record) in records.dropFirst().enumerated() {
            let row = index + 2
            func invalid(_ message: String, receipt: ClientReceipt? = nil) {
                rows.append(.init(id: row, status: .invalid(message), receipt: receipt))
            }
            let cells = record.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cells.count == 9 else { invalid("Expected nine columns."); continue }
            let kind: PaymentSource.Kind
            switch cells[0] {
            case "direct": kind = .directBank
            case "platform": kind = .intermediary
            default: invalid("Kind must be direct or platform."); continue
            }
            guard let invoiceID = UUID(uuidString: cells[4]), let invoice = invoices[invoiceID], !invoice.isDraft else {
                invalid("Choose an existing issued invoice by ID."); continue
            }
            guard cells[7].uppercased() == invoice.total.currency else {
                invalid("The receipt currency must match the invoice."); continue
            }
            guard let day = localDate(cells[8], timeZone: timeZone) else {
                invalid("Use YYYY-MM-DD on or after the invoice date."); continue
            }
            let date = instants?[index] ?? day
            guard calendar.isDate(date, inSameDayAs: day), date >= invoice.issued else {
                invalid("Use YYYY-MM-DD on or after the invoice date."); continue
            }
            guard kind != .directBank || cells[6].isEmpty else {
                invalid("Leave the fee blank for direct bank receipts."); continue
            }
            do {
                let source = try PaymentSource(platform: cells[1], account: cells[2], kind: kind)
                let reference = try TransactionReference(source: source, externalID: cells[3])
                let gross = try Money(exactText: cells[5], currency: cells[7])
                let fee = cells[6].isEmpty ? nil : try Money(exactText: cells[6], currency: cells[7])
                let receipt = try ClientReceipt(reference: reference, invoiceID: invoice.id, gross: gross,
                                                fee: fee, receivedAt: date)
                if reversed.contains(reference) {
                    invalid("This reference was reversed. Review Corrections before entering a new reference.", receipt: receipt)
                    continue
                }
                if let existing = known[reference] {
                    if existing == receipt {
                        rows.append(.init(id: row, status: .duplicate, receipt: receipt))
                    } else {
                        invalid("The source and reference already identify a different receipt.", receipt: receipt)
                    }
                    continue
                }
                guard !gateway.conflicts(with: reference) else {
                    invalid("This WooCommerce or gateway reference is already used in another source. Check the original payment.", receipt: receipt)
                    continue
                }
                guard let total = try? paid[invoice.id, default: 0].addingExactly(gross.amount),
                      (try? invoice.adjustedAmount.subtractingExactly(total)) != nil else {
                    invalid("These amounts cannot be combined exactly.", receipt: receipt); continue
                }
                guard total <= invoice.adjustedAmount else {
                    invalid("This receipt exceeds the invoice's outstanding amount.", receipt: receipt); continue
                }
                paid[invoice.id] = total
                if !seen.insert(match(receipt)).inserted { possibleDuplicates.insert(row) }
                gateway.insert(reference)
                known[reference] = receipt
                rows.append(.init(id: row, status: .ready, receipt: receipt))
            } catch ReconciliationError.invalidReference {
                invalid("Platform, account and reference are required.")
            } catch ReconciliationError.invalidFee {
                invalid("Platform fee cannot exceed the gross receipt.")
            } catch {
                invalid("Enter exact positive decimal amounts without grouping separators.")
            }
        }
        return PaymentImportPreview(possibleDuplicates: possibleDuplicates, rows: rows, originalReceipts: snapshot.receipts)
    }

    static func localDate(_ text: String, timeZone: TimeZone) -> Date? {
        let pieces = text.split(separator: "-", omittingEmptySubsequences: false)
        guard pieces.map(\.count) == [4, 2, 2], text.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let year = Int(pieces[0]), year > 0, let month = Int(pieces[1]), let day = Int(pieces[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        let actual = calendar.dateComponents([.year, .month, .day], from: date)
        return actual.year == year && actual.month == month && actual.day == day ? date : nil
    }

    /// Supports comma-separated UTF-8, quoted fields, escaped quotes, LF and CRLF.
    /// Embedded newlines inside fields are deliberately outside this template.
    static func records(in text: String) throws -> [[String]] {
        enum State { case unquoted, quoted, afterQuote }
        var result: [[String]] = []
        var row: [String] = []
        var field = ""
        var state = State.unquoted
        func finishField() {
            row.append(field)
            field = ""
            state = .unquoted
        }
        func finishRow() throws {
            finishField()
            if row != [""] {
                result.append(row)
                guard result.count <= maxRows + 1 else { throw PaymentCSVError.tooManyRows }
            }
            row = []
        }
        for character in text {
            switch state {
            case .unquoted:
                if character == "\"" {
                    guard field.isEmpty else { throw PaymentCSVError.invalidCSV }
                    state = .quoted
                } else if character == "," {
                    finishField()
                } else if character.isNewline {
                    try finishRow()
                } else {
                    field.append(character)
                }
            case .quoted:
                if character == "\"" {
                    state = .afterQuote
                } else {
                    guard !character.isNewline else { throw PaymentCSVError.invalidCSV }
                    field.append(character)
                }
            case .afterQuote:
                if character == "\"" {
                    field.append(character)
                    state = .quoted
                } else if character == "," {
                    finishField()
                } else if character.isNewline {
                    try finishRow()
                } else {
                    throw PaymentCSVError.invalidCSV
                }
            }
        }
        guard state != .quoted else { throw PaymentCSVError.invalidCSV }
        if !row.isEmpty || !field.isEmpty || state == .afterQuote { try finishRow() }
        return result
    }
}
