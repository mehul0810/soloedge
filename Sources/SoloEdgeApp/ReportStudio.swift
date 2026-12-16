import Charts
import LedgerCore
import SwiftUI

/// All visual groupings share the reconciled ledger's exact half-open boundaries.
struct ReportStudioData: Sendable {
    struct Query: Hashable, Sendable {
        let revision: UUID
        let interval: DateInterval
        let zone: TimeZone
        let period: ReportPeriod
        let fiscalMonth: Int
    }

    struct Slice: Identifiable, Sendable {
        let range: DateInterval
        let report: BusinessReport
        var id: Date { range.start }
    }

    let query: Query
    let current: Slice
    let previous: Slice?
    let buckets: [Slice]
    let breakdown: [Slice]

    var currencies: [String] {
        Set(current.report.currencies).union(current.report.pendingPayouts.keys).sorted()
    }

    init(snapshot: LedgerSnapshot, query: Query) throws {
        self.query = query
        let calendar = AccountingCalendar.calendar(in: query.zone)
        let window = query.interval
        let ledger = try snapshot.reconciledLedger()
        func slice(_ range: DateInterval) throws -> Slice {
            try Task.checkCancellation()
            return Slice(range: range, report: try ledger.report(range))
        }
        current = try slice(window)
        let prior = try? query.period.interval(containing: window.start.addingTimeInterval(-1),
                                             in: query.zone, fiscalYearStartMonth: query.fiscalMonth)
        previous = prior.flatMap { try? slice($0) }
        let days = calendar.dateComponents([.day], from: window.start, to: window.end).day ?? 0
        guard days > 0 else { throw LedgerError.invalidDates }
        func divide(_ count: Int, months: Bool = false) throws -> [Slice] {
            var result = [Slice]()
            var start = window.start
            for index in 1...count {
                let end: Date
                if index == count { end = window.end }
                else if months {
                    end = try AccountingCalendar.monthStart(index * (12 / count), from: window.start, in: calendar)
                } else {
                    let offset = (days * index + count - 1) / count
                    guard let day = calendar.date(byAdding: .day, value: offset, to: window.start) else {
                        throw LedgerError.invalidDates
                    }
                    end = calendar.startOfDay(for: day)
                }
                guard end > start, end <= window.end else { throw LedgerError.invalidDates }
                result.append(try slice(DateInterval(start: start, end: end)))
                start = end
            }
            return result
        }
        switch query.period {
        case .month:
            buckets = (try? divide(8)) ?? []
            breakdown = (try? divide(2)) ?? []
        case .quarter:
            buckets = (try? divide(9)) ?? []
            breakdown = (try? (0..<3).map { index in
                let start = try AccountingCalendar.monthStart(index, from: window.start, in: calendar)
                let end = try AccountingCalendar.monthStart(index + 1, from: window.start, in: calendar)
                return try slice(DateInterval(start: start, end: end))
            }) ?? []
        case .year:
            buckets = (try? divide(12, months: true)) ?? []
            breakdown = (try? divide(4, months: true)) ?? []
        }
        try Task.checkCancellation()
    }

    static func label(_ range: DateInterval, in calendar: Calendar) -> String {
        let format = Date.IntervalFormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone)
        return format.format(range.start..<range.end.addingTimeInterval(-1))
    }
}

struct ReportStudio: View {
    typealias Slice = ReportStudioData.Slice
    let data: ReportStudioData
    let code: String
    let hasRetainers: Bool
    @Environment(\.calendar) private var calendar
    private let blue = Color(red: 0.09, green: 0.31, blue: 0.91)
    private let pale = Color(red: 0.65, green: 0.79, blue: 1)
    private var totals: BusinessReport { data.current.report }

    private enum Metric: String, CaseIterable {
        case collected = "Collected", expenses = "Expenses", net = "Net bank cash"
    }

    private func amount(_ metric: Metric, in report: BusinessReport) -> Decimal {
        switch metric {
        case .collected: report.invoiceTotals[code]?.received ?? 0
        case .expenses: report.invoiceTotals[code]?.spent ?? 0
        case .net: report.cashActivity[code]?.net ?? 0
        }
    }

    private func money(_ amount: Decimal) -> String {
        amount.formatted(.currency(code: code).precision(.fractionLength(2...38)))
    }

    private func label(_ slice: Slice) -> String {
        ReportStudioData.label(slice.range, in: calendar)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 0) {
                ForEach(Metric.allCases, id: \.rawValue) { metric in
                    if metric != .collected { Divider().padding(.horizontal, 16) }
                    metricView(metric)
                }
            }.fixedSize(horizontal: false, vertical: true)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    chart.frame(minWidth: 405)
                    Divider()
                    comparison.frame(minWidth: 205, idealWidth: 232, maxWidth: 280)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 20) { chart; comparison }
            }
            Divider()
            breakdown
            Divider()
            details
        }
        .padding(20)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .padding(.bottom, 18)
    }

    private func metricView(_ metric: Metric) -> some View {
        let value = amount(metric, in: totals)
        let previous = data.previous.map { amount(metric, in: $0.report) } ?? 0
        let change: Decimal? = previous > 0 ? (value - previous) / previous : nil
        return VStack(alignment: .leading, spacing: 7) {
            Text(metric.rawValue).font(.headline)
            Text(money(value)).font(.system(size: 32, weight: .bold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.56)
                .help(code + " " + value.displayAmount).textSelection(.enabled)
            if data.previous == nil {
                Text("Comparison unavailable").foregroundStyle(.secondary)
            } else if let change, !change.isNaN {
                let percent = change.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always()))
                HStack(spacing: 4) {
                    Text(percent).fontWeight(.medium)
                        .foregroundStyle(change > 0 && metric != .expenses ? Color(red: 0, green: 0.46, blue: 0.38) : Color.secondary)
                    Text("vs. previous period").foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.82)
            } else {
                Text("Previously " + money(previous)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.82)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Compare periods").font(.title2.bold())
            if let prior = data.previous {
                Text("Previous period").font(.headline)
                Text(label(prior)).foregroundStyle(.secondary)
                ForEach(Metric.allCases, id: \.rawValue) { metric in
                    if metric != .collected { Divider() }
                    LabeledContent(metric.rawValue) {
                        Text(money(amount(metric, in: prior.report))).fontWeight(.medium).monospacedDigit()
                    }
                }
            } else { Text("Previous period unavailable") }
        }.textSelection(.enabled)
    }

    private func axis(_ slice: Slice) -> String {
        let start = slice.range.start
        switch data.query.period {
        case .month:
            return "\(calendar.component(.day, from: start))–\(calendar.component(.day, from: slice.range.end.addingTimeInterval(-1)))"
        case .quarter:
            return start.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day())
        case .year:
            return start.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated))
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Cash flow").font(.title2.bold())
            Text(code + "  ·  " + label(data.current)).foregroundStyle(.secondary)
            if data.buckets.isEmpty { Text("Chart unavailable for this period.") }
            Chart {
                ForEach(data.buckets) { slice in
                    let deposits = slice.report.bankDeposits[code, default: 0]
                    let expenses = amount(.expenses, in: slice.report)
                    BarMark(x: .value("Period", axis(slice)), y: .value("Bank deposits", deposits))
                        .position(by: .value("Flow", "Deposits")).foregroundStyle(blue)
                        .cornerRadius(2)
                        .accessibilityLabel("Bank deposits " + label(slice)).accessibilityValue(money(deposits))
                    BarMark(x: .value("Period", axis(slice)), y: .value("Expenses", expenses))
                        .position(by: .value("Flow", "Expenses")).foregroundStyle(pale)
                        .cornerRadius(2)
                        .accessibilityLabel("Expenses " + label(slice)).accessibilityValue(money(expenses))
                }
            }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) }
            .chartXAxis { AxisMarks { value in
                if value.index.isMultiple(of: data.buckets.count > 8 ? 2 : 1) { AxisValueLabel() }
            } }
            .frame(height: 174)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(blue).frame(width: 12, height: 12)
                Text("Deposits " + money(totals.bankDeposits[code, default: 0]))
                RoundedRectangle(cornerRadius: 3).fill(pale).frame(width: 12, height: 12).padding(.leading, 10)
                Text("Expenses " + money(amount(.expenses, in: totals)))
            }.font(.callout).frame(maxWidth: .infinity)
        }
    }

    private var breakdown: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Period breakdown").font(.title2.bold())
            if data.breakdown.isEmpty { Text("Breakdown unavailable for this period.") }
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 9) {
                GridRow {
                    Text("Period").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Metric.allCases, id: \.rawValue) { Text($0.rawValue + " (" + code + ")") }
                }.foregroundStyle(.secondary)
                ForEach(data.breakdown) { slice in
                    Divider()
                    row(slice)
                }
                row(data.current).fontWeight(.bold)
                    .background(RoundedRectangle(cornerRadius: 7).fill(blue.opacity(0.09)).padding(-6))
            }
            .monospacedDigit().textSelection(.enabled).padding(.vertical, 6)
        }
    }

    private func row(_ slice: Slice) -> some View {
        GridRow {
            Text(label(slice))
            ForEach(Metric.allCases, id: \.rawValue) { metric in
                Text(amount(metric, in: slice.report).displayAmount)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Invoice and bank totals · " + code).font(.title3.bold())
            LabeledContent("Billed", value: (totals.invoiceTotals[code]?.invoiced ?? 0).displayAmount)
            LabeledContent("Outstanding at close", value: (totals.invoiceTotals[code]?.outstanding ?? 0).displayAmount)
            LabeledContent("Overdue at close", value: (totals.invoiceTotals[code]?.overdue ?? 0).displayAmount)
            LabeledContent("Platform fees", value: totals.fees[code, default: 0].displayAmount)
            LabeledContent("Pending platform proceeds at close", value: totals.pendingPayouts[code, default: 0].displayAmount)
            LabeledContent("Bank deposits", value: totals.bankDeposits[code, default: 0].displayAmount)
            if hasRetainers {
                LabeledContent("Closing MRR (per month)", value: totals.closingMRR[code, default: 0].displayAmount)
            }
            Text("Collected includes payments before fees. Net bank cash equals deposits less recorded expenses.")
                .foregroundStyle(.secondary)
            Text(hasRetainers ? "Closing MRR is the monthly rate of active retainers at period close." :
                    "Add a retainer to a project to track closing MRR.")
                .foregroundStyle(.secondary)
        }.monospacedDigit().textSelection(.enabled)
    }
}
