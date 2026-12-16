import LedgerCore
import SwiftUI

enum InvoiceStudio {
    static let cobalt = Color(red: 29/255, green: 78/255, blue: 216/255)
    static let emphasis = Color(red: 30/255, green: 64/255, blue: 175/255)
    static let paper = Color(nsColor: .textBackgroundColor)
}

struct InvoiceBadge: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence
    let status: InvoiceFilter.Status

    private var ink: Color {
        if prominence == .increased { return .white }
        switch status {
        case .paid: return scheme == .dark ? .mint : Color(red: 0, green: 0.38, blue: 0.25)
        case .overdue: return scheme == .dark ? .pink : Color(red: 0.68, green: 0.14, blue: 0.1)
        case .open: return scheme == .dark ? .orange : Color(red: 0.62, green: 0.28, blue: 0)
        default: return .primary
        }
    }

    private var symbol: String {
        switch status {
        case .paid: "checkmark"
        case .open, .overdue: "exclamationmark.circle"
        default: "doc"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(status.title)
        }.font(.system(size: 12, weight: .medium)).lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(ink.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct InvoiceInspectorHeader: View {
    @Environment(\.calendar) private var calendar
    let invoice: Invoice
    let split: Bool
    let paid: Decimal
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Invoice").foregroundStyle(.secondary)
                Spacer()
                Button(split ? "Close Details" : "Back to Invoices",
                       systemImage: split ? "xmark" : "chevron.left", action: close)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut("[").help(split ? "Close details (⌘[)" : "Back to invoices (⌘[)")
            }
            HStack {
                Text(invoice.number ?? String(invoice.id.uuidString.prefix(8)))
                    .font(.system(size: 30, weight: .bold)).textSelection(.enabled)
                    .lineLimit(1).minimumScaleFactor(0.6).truncationMode(.middle)
                    .help(invoice.number ?? invoice.id.uuidString)
                Spacer()
                InvoiceBadge(status: invoice.isDraft ? .draft : invoice.adjustedAmount == paid ? .paid :
                                invoice.due < calendar.startOfDay(for: .now) ? .overdue : .open)
            }
        }.padding(.horizontal, 22).padding(.vertical, 16)
    }
}

struct InvoiceSummary: View {
    @Environment(\.calendar) private var accounting
    let company: String
    let project: String
    let invoice: Invoice
    let outstanding: Decimal
    let export: () -> Void

    private var printCalendar: Calendar {
        invoice.issuanceZone.flatMap(TimeZone.init(identifier:)).map(AccountingCalendar.calendar(in:)) ?? accounting
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).frame(width: 85, alignment: .leading)
            Text(value).textSelection(.enabled)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            field("Client", company).fontWeight(.semibold)
            field("Project", project)
            field("Date", invoice.issued.accountingDate(printCalendar))
            field("Due", invoice.due.accountingDate(printCalendar))
            if let template = invoice.details?.template { field("Template", template.rawValue.capitalized) }
            if let zone = invoice.issuanceZone, zone != accounting.timeZone.identifier {
                Text("Printed dates use " + zone + ". Reports use " + accounting.timeZone.identifier + ".")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !invoice.lines.isEmpty {
                Divider()
                Text("Line items").font(.title2.bold())
                HStack {
                    Text("Description")
                    Spacer()
                    Text("Amount")
                }.font(.callout).foregroundStyle(.secondary)
                ForEach(invoice.lines) { line in
                    Divider()
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(line.description)
                            if let calculation = line.calculation {
                                Text(calculation).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }.textSelection(.enabled)
                        Spacer()
                        Text(line.amount.decimalText).monospacedDigit().textSelection(.enabled)
                    }
                }
            }
            if let tax = invoice.details?.gst {
                field("GST", tax.treatment + (tax.hasRate ? " · \(tax.rate)%" : ""))
            }
            Divider()
            HStack {
                Text(invoice.isDraft ? "Draft total" : "Total")
                Spacer()
                Text(invoice.total.amount.displayAmount + " " + invoice.total.currency)
                    .monospacedDigit().textSelection(.enabled)
            }.font(.title2.bold())
            if !invoice.isDraft {
                if outstanding == 0 {
                    Text(invoice.gstNotes.contains { $0.kind == .credit } ? "No balance due" : "Paid in full").foregroundStyle(.secondary)
                } else {
                    Text((outstanding < invoice.adjustedAmount ? "Partially paid · " : "") +
                         invoice.total.currency + " " + outstanding.displayAmount + " outstanding")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Button(action: export) {
                Label(!invoice.isDraft && invoice.number != nil ? "Export Final PDF…" : "Export PDF Preview…",
                      systemImage: "doc.richtext")
                    .foregroundStyle(Color.accentColor).fontWeight(.medium)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color.accentColor.opacity(0.025), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor.opacity(0.4)))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 6)
        }.font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
}
