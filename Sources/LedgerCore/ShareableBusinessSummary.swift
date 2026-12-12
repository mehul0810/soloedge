import Foundation

public enum BusinessSummaryExportError: Error {
    case unrepresentableAmount
}

/// Explicit allowlist: exports period metadata and currency aggregates only.
/// The snapshot itself, descriptions, workspace identities and source
/// references must never be encoded by this exporter.
public enum ShareableBusinessSummary {
    public static func json(from snapshot: LedgerSnapshot, period: ReportPeriod, containing date: Date,
                            timeZone: TimeZone, fiscalYearStartMonth: Int = 4) throws -> Data {
        let interval = try period.interval(containing: date, in: timeZone,
                                           fiscalYearStartMonth: fiscalYearStartMonth)
        let report = try snapshot.reconciledLedger().report(interval)
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.calendar = Calendar(identifier: .gregorian)
        dateFormat.timeZone = timeZone
        dateFormat.dateFormat = "yyyy-MM-dd"

        let periodLabel: String = switch period {
        case .month: "month"
        case .quarter: "quarter"
        case .year: "year"
        }
        let cash = report.cashActivity
        let hasRetainers = !snapshot.retainers.isEmpty
        let rows = try report.currencies.map { currency in
            let invoice = report.invoiceTotals[currency]
            let activity = cash[currency]
            return try CurrencyRow(currency: currency,
                                   billed: exact(invoice?.invoiced ?? 0),
                                   collected: exact(invoice?.received ?? 0),
                                   outstandingAtClose: exact(invoice?.outstanding ?? 0),
                                   platformFees: exact(report.fees[currency, default: 0]),
                                   pendingPlatformProceedsAtClose: exact(report.pendingPayouts[currency, default: 0]),
                                   bankDeposits: exact(activity?.bankDeposits ?? 0),
                                   recordedExpenses: exact(activity?.expenses ?? 0),
                                   netBankCash: exact(activity?.net ?? 0),
                                   closingMonthlyRecurringRevenue: hasRetainers
                                       ? exact(report.closingMRR[currency, default: 0]) : nil)
        }
        let document = Summary(
            period: periodLabel, startInclusive: dateFormat.string(from: interval.start),
            endExclusive: dateFormat.string(from: interval.end),
            fiscalYearStartMonth: period == .month ? nil : fiscalYearStartMonth,
            closingMonthlyRecurringRevenueAvailable: hasRetainers, currencies: rows
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(document)
    }

    private static func exact(_ value: Decimal) throws -> String {
        guard !value.isNaN else { throw BusinessSummaryExportError.unrepresentableAmount }
        var decimal = value
        return NSDecimalString(&decimal, Locale(identifier: "en_US_POSIX"))
    }

    private struct Summary: Encodable {
        let version = 1
        let format = "SoloEdge shareable business summary"
        let period: String
        let startInclusive: String
        let endExclusive: String
        let fiscalYearStartMonth: Int?
        let closingMonthlyRecurringRevenueAvailable: Bool
        let currencies: [CurrencyRow]
        let interpretation = [
            "All amounts are decimal strings. Currencies are separate and must not be summed.",
            "Net bank cash is actual bank deposits minus recorded expenses, not profit.",
            "Collected invoice amounts can include platform receipts not yet paid to the bank.",
            "Closing monthly recurring revenue is the monthly run rate just before the period ended, not a total of receipts."
        ]
    }

    private struct CurrencyRow: Encodable {
        let currency: String
        let billed: String
        let collected: String
        let outstandingAtClose: String
        let platformFees: String
        let pendingPlatformProceedsAtClose: String
        let bankDeposits: String
        let recordedExpenses: String
        let netBankCash: String
        let closingMonthlyRecurringRevenue: String?
    }
}
