import AppKit
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct GSTReportSection: View {
    let snapshot: LedgerSnapshot
    @Environment(\.calendar) private var calendar
    @Binding var month: Date
    @State private var notice: String?

    var body: some View {
        Section("GST worksheets") {
            DatePicker("Month containing", selection: $month, displayedComponents: .date)
            if let period = calendar.dateInterval(of: .month, for: month),
               let report = try? GSTReport(snapshot: snapshot, period: period) {
                if report.rows.isEmpty { Text("No GST documents issued this month.").foregroundStyle(.secondary) }
                ForEach(report.totals.keys.sorted(), id: \.self) { currency in
                    if let totals = report.totals[currency] {
                        DisclosureGroup(currency + " · " + totals.gross.displayAmount) {
                            LabeledContent("Domestic taxable value", value: totals.taxable.displayAmount)
                            LabeledContent("Exempt", value: totals.exempt.displayAmount)
                            LabeledContent("Exports", value: totals.exports.displayAmount)
                            LabeledContent("CGST", value: totals.central.displayAmount)
                            LabeledContent("SGST", value: totals.state.displayAmount)
                            LabeledContent("UTGST", value: totals.territory.displayAmount)
                            LabeledContent("IGST", value: totals.integrated.displayAmount)
                        }
                    }
                }
                let expenses = snapshot.expenses.filter {
                    $0.date >= period.start && $0.date < period.end && $0.includedGST != nil
                }
                if !expenses.isEmpty {
                    DisclosureGroup("GST included in expenses (INR) · " + String(expenses.count)) {
                        Text("Recorded amounts only. Review eligibility separately before claiming any input credit.")
                            .foregroundStyle(.secondary)
                        ForEach(expenses, id: \.id) { expense in
                            LabeledContent(expense.date.accountingDate(calendar) + " · " + (expense.memo ?? expense.categoryName),
                                           value: expense.includedGST?.decimalText ?? "")
                        }
                        Button("Export Expense GST…") {
                            let dates = DateFormatter()
                            dates.locale = Locale(identifier: "en_US_POSIX")
                            dates.timeZone = calendar.timeZone
                            dates.dateFormat = "yyyy-MM-dd"
                            var data = "Date,Expense ID,Category,Total INR,Included GST INR\r\n"
                            for expense in expenses {
                                let fields = [dates.string(from: expense.date), expense.id.uuidString, expense.categoryName,
                                              expense.money.decimalText, expense.includedGST?.decimalText ?? ""]
                                data += fields.joined(separator: ",") + "\r\n"
                            }
                            export(Data(data.utf8), filename: "GST-expenses.csv")
                        }.buttonStyle(.studioSecondary)
                    }
                }
                if !report.rows.isEmpty {
                    Text("Includes issued GST invoices and notes by document date. Use this worksheet for GSTR-1 and GSTR-3B preparation with your accountant. It excludes input credits, currency conversion and filing.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Export GSTR-1 details…") {
                        export(report.csv(timeZone: calendar.timeZone), filename: "GSTR-1-outward.csv")
                    }.buttonStyle(.studioSecondary)
                    Button("Export GSTR-3B summary…") {
                        do {
                            try export(report.summaryCSV(timeZone: calendar.timeZone), filename: "GSTR-3B-outward.csv")
                        } catch { notice = "Couldn’t total this month exactly. Review the source documents." }
                    }.buttonStyle(.studioSecondary)
                }
                if let notice { Text(notice) }
            } else { Text("Couldn’t calculate this period.") }
        }
    }

    private func export(_ data: Data, filename: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.message = "This unencrypted worksheet contains private tax details. Choose a new private filename."
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .withoutOverwriting)
                notice = "Saved " + url.lastPathComponent
            } catch { notice = "Couldn’t save this export. Choose a new filename in a writable folder." }
        }
    }
}
