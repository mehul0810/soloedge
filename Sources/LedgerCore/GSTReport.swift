import Foundation

public struct GSTReport: Sendable {
    public struct Row: Sendable {
        public let date: Date
        public let number, type, original, currency: String
        public let gst: GST
        public let amounts: GSTAmounts
        public let sign: Decimal
    }

    public struct Totals: Sendable {
        public private(set) var taxable: Decimal = 0, exempt: Decimal = 0, exports: Decimal = 0
        public private(set) var central: Decimal = 0, state: Decimal = 0, territory: Decimal = 0, integrated: Decimal = 0
        public private(set) var gross: Decimal = 0
        mutating func add(_ row: Row) throws {
            let a = row.amounts, sign = row.sign
            if row.gst.isExport { try exports.accumulate(a.value * sign) }
            else if row.gst.mode == .exempt { try exempt.accumulate(a.value * sign) }
            else { try taxable.accumulate(a.value * sign) }
            try central.accumulate(a.central * sign)
            try state.accumulate(a.state * sign)
            try territory.accumulate(a.territory * sign)
            try integrated.accumulate(a.integrated * sign)
            try gross.accumulate(a.gross * sign)
        }
    }

    public let rows: [Row]
    public let totals: [String: Totals]
    public init(snapshot: LedgerSnapshot, period: DateInterval) throws {
        var results: [Row] = [], sums: [String: Totals] = [:]
        for invoice in snapshot.invoices where !invoice.isDraft && invoice.issued < period.end {
            guard let gst = invoice.details?.gst, let number = invoice.number else { continue }
            if invoice.issued >= period.start {
                results.append(Row(date: invoice.issued, number: number, type: gst.title, original: "",
                                   currency: invoice.total.currency, gst: gst,
                                   amounts: try gst.calculate(InvoiceLine.total(for: invoice.lines)), sign: 1))
            }
            for note in invoice.gstNotes where note.date >= period.start && note.date < period.end {
                results.append(Row(date: note.date, number: note.number, type: note.kind.rawValue, original: number,
                                   currency: invoice.total.currency, gst: gst, amounts: try gst.calculate(note.subtotal),
                                   sign: note.sign))
            }
        }
        for row in results { try sums[row.currency, default: Totals()].add(row) }
        totals = sums
        rows = results.sorted { ($0.date, $0.number) < ($1.date, $1.number) }
    }

    private func field(_ string: String) -> String {
        let raw = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = raw.first.map { "=+-@".contains($0) } == true ? "'" + raw : raw
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Separate suppliers and currencies. No implicit foreign-exchange estimate.
    public func summaryCSV(timeZone: TimeZone) throws -> Data {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.timeZone = timeZone
        dates.dateFormat = "yyyy-MM"
        var groups: [String: Totals] = [:]
        for row in rows {
            let g = row.gst
            let labels = [dates.string(from: row.date), g.supplier, g.mode.rawValue, g.hasRate ? g.rate : "", row.currency]
            let key = labels.map(field).joined(separator: ",")
            try groups[key, default: Totals()].add(row)
        }
        var output = "Month,Supplier GSTIN,Supply,Rate percent,Currency,Value,CGST,SGST,UTGST,IGST,Gross\r\n"
        for key in groups.keys.sorted() {
            guard let row = groups[key] else { continue }
            let value = try row.taxable.addingExactly(row.exempt).addingExactly(row.exports)
            let values = [value, row.central, row.state, row.territory, row.integrated, row.gross]
            output += key + "," + values.map { String(describing: $0) }.joined(separator: ",") + "\r\n"
        }
        return Data(output.utf8)
    }

    public func csv(timeZone: TimeZone) -> Data {
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.timeZone = timeZone
        dates.dateFormat = "yyyy-MM-dd"
        var output = "Date,Type,Number,Original,Supplier GSTIN,Recipient GSTIN,Supply,Place code,Place,SAC,Rate percent,Currency,Value,CGST,SGST,UTGST,IGST,Gross\r\n"
        for row in rows {
            let g = row.gst, a = row.amounts
            let labels = [dates.string(from: row.date), row.type, row.number, row.original, g.supplier,
                          g.recipient, g.mode.rawValue, g.placeCode, g.place, g.sac, g.rate, row.currency]
            let amounts = [a.value, a.central, a.state, a.territory, a.integrated, a.gross]
            output += (labels.map(field) + amounts.map { String(describing: $0 * row.sign) }).joined(separator: ",") + "\r\n"
        }
        return Data(output.utf8)
    }
}
