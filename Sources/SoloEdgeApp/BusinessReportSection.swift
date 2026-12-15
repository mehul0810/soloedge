import Foundation
import LedgerCore
import SwiftUI

struct BusinessReportSection: View {
    @Environment(\.calendar) private var accounting
    let snapshot: LedgerSnapshot

    @State private var page = ReportPage.totals
    private struct Query: Hashable {
        let revision: UUID
        let interval: DateInterval
        let zone: TimeZone
    }
    @State private var period: ReportPeriod = .month
    @Binding var anchorDate: Date
    @State private var yearStart = YearStart.april
    @State private var summary: BusinessSummaryDocument?
    @State private var summaryError = false

    private enum YearStart: Hashable {
        case january, april
        var month: Int { self == .april ? 4 : 1 }
    }

    var body: some View {
        Section("Business reports") {
            Picker("Reporting period", selection: $period) {
                Text("Month").tag(ReportPeriod.month)
                Text("Quarter").tag(ReportPeriod.quarter)
                Text("Annual").tag(ReportPeriod.year)
            }
            if period != .month {
                Picker("Reporting year", selection: $yearStart) {
                    Text("April to March").tag(YearStart.april)
                    Text("January to December").tag(YearStart.january)
                }
            }
            DatePicker("Date within report period", selection: $anchorDate, displayedComponents: .date)
            Button("Preview Shareable Summary…", action: prepareSummary)
            if summaryError {
                Text("Could not generate a shareable summary. The ledger was not changed.")
                    .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $summary) { BusinessSummaryPreview(summary: $0) }
        Picker("Report", selection: $page) {
            ForEach(ReportPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        if page == .totals {
            reportContent
        } else if let interval = try? period.interval(containing: anchorDate, in: accounting.timeZone,
                                                      fiscalYearStartMonth: yearStart.month) {
            Text("\(interval.start.accountingDate(accounting)) through \(interval.end.addingTimeInterval(-1).accountingDate(accounting))")
            ReportBreakdown(page: page, snapshot: snapshot, period: period, anchor: anchorDate, yearStart: yearStart.month)
                .id(Query(revision: snapshot.revision, interval: interval, zone: accounting.timeZone))
        } else {
            Text("Choose a valid reporting period.")
        }
    }

    private func prepareSummary() {
        do {
            let data = try ShareableBusinessSummary.json(from: snapshot, period: period,
                                                         containing: anchorDate, timeZone: accounting.timeZone,
                                                         fiscalYearStartMonth: yearStart.month)
            summary = BusinessSummaryDocument(data: data)
            summaryError = false
        } catch {
            summaryError = true
        }
    }

    @ViewBuilder
    private var reportContent: some View {
        if let interval = try? period.interval(containing: anchorDate, in: accounting.timeZone,
                                                fiscalYearStartMonth: yearStart.month),
           let report = try? snapshot.reconciledLedger().report(interval) {
            let start = interval.start.accountingDate(accounting)
            let last = interval.end.addingTimeInterval(-1).accountingDate(accounting)
            let cash = report.cashActivity
            Section {
                Text("\(start) through \(last)")
                if report.currencies.isEmpty {
                    Text("No ledger activity for this period.").foregroundStyle(.secondary)
                }
            }
            ForEach(report.currencies, id: \.self) { currency in
                CurrencyReportRow(currency: currency, totals: report.invoiceTotals[currency], cash: cash[currency],
                                  platformFees: report.fees[currency, default: 0],
                                  pendingProceeds: report.pendingPayouts[currency, default: 0],
                                  closingMRR: snapshot.retainers.isEmpty ? nil : report.closingMRR[currency, default: 0])
            }
            Section {
                Text("Billed and collected track invoices. Net bank cash is deposits minus recorded expenses, not profit.")
                if snapshot.retainers.isEmpty {
                    Text("Closing MRR is unavailable. Select a project and add a retainer to start tracking it.")
                } else {
                    Text("Closing MRR is the monthly run rate of active retainers at period close, not a total of receipts.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else {
            Text("The report could not be calculated.").foregroundStyle(.secondary)
        }
    }
}

private struct CurrencyReportRow: View {
    let currency: String
    let totals: Totals?
    let cash: CashActivity?
    let platformFees: Decimal
    let pendingProceeds: Decimal
    let closingMRR: Decimal?

    var body: some View {
        Section {
            LabeledContent("Billed", value: (totals?.invoiced ?? 0).description)
            LabeledContent("Collected", value: (totals?.received ?? 0).description)
            LabeledContent("Outstanding at close", value: (totals?.outstanding ?? 0).description)
            LabeledContent("Overdue at close", value: (totals?.overdue ?? 0).description)
            LabeledContent("Platform fees", value: platformFees.description)
            LabeledContent("Pending platform proceeds at close", value: pendingProceeds.description)
            LabeledContent("Bank deposits", value: (cash?.bankDeposits ?? 0).description)
            LabeledContent("Recorded expenses", value: (cash?.expenses ?? 0).description)
            LabeledContent("Net bank cash", value: (cash?.net ?? 0).description)
            if let closingMRR {
                LabeledContent("Closing MRR (per month)", value: closingMRR.description)
            }
        } header: {
            Text(currency)
        }
        .monospacedDigit()
    }
}
