import LedgerCore
import SwiftUI

struct GSTNoteSection: View {
    let invoice: Invoice
    let snapshot: LedgerSnapshot
    let validate: () throws -> Void
    let save: (GSTNote) throws -> Void

    @Environment(\.calendar) private var calendar
    @State private var kind = GSTNote.Kind.credit
    @State private var number = ""
    @State private var value = ""
    @State private var reason = ""
    @State private var date = Date.now
    @State private var notice: String?
    @State private var confirm = false

    var body: some View {
        if let gst = invoice.details?.gst, !invoice.isDraft {
            LabeledContent("GST", value: gst.treatment + (gst.hasRate ? " · \(gst.rate)%" : ""))
            if !invoice.gstNotes.isEmpty {
                LabeledContent("After adjustments", value: invoice.total.currency + " " + invoice.adjustedAmount.displayAmount)
                    .font(.headline).monospacedDigit()
            }
            ForEach(invoice.gstNotes) { item in
                Button("Export \(item.kind.rawValue.lowercased()) \(item.number)…") { export(item) }.buttonStyle(.studioLink)
            }
            DisclosureGroup("Issue a credit or debit note") {
                Picker("Document", selection: $kind) {
                    ForEach(GSTNote.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                TextField("Note number", text: $number)
                DatePicker("Note date", selection: $date, in: ...Date.now, displayedComponents: .date)
                TextField("Service value before tax (\(invoice.total.currency))", text: $value)
                TextField("Reason", text: $reason)
                if let base = try? Money(exactText: value, currency: invoice.total.currency),
                   let calculated = try? gst.calculate(base) {
                    let item = GSTNote(kind: kind, number: number, date: calendar.startOfDay(for: date),
                                       reason: reason, subtotal: base, timeZone: calendar.timeZone)
                    let effect = (kind == .credit ? "Reduce" : "Increase") + " billed by " +
                        base.currency + " " + calculated.gross.displayAmount
                    Text(effect).font(.headline).monospacedDigit()
                    Button("Review Note…") { confirm = true }
                        .buttonStyle(.studioPrimary)
                        .disabled(item.number.isEmpty || item.reason.isEmpty)
                        .confirmationDialog(effect + "?", isPresented: $confirm) {
                            Button("Issue Note") {
                                do {
                                    try save(item)
                                    number = ""; value = ""; reason = ""; notice = nil
                                } catch let error as GSTError { notice = error.localizedDescription }
                                catch BillingError.duplicateNumber { notice = "Choose an unused document number." }
                                catch LedgerError.invalidPayment { notice = "The credit would exceed the unpaid balance." }
                                catch { notice = "Couldn’t save this note. Check the ledger and reopen it." }
                            }
                        } message: {
                            Text("This permanently records the note and changes the outstanding balance. No money moves. Nothing is filed or sent.")
                        }
                } else if !value.isEmpty {
                    Text("Enter a positive amount with up to two decimals.")
                }
            }
            if let notice { Text(notice).foregroundStyle(.red) }
        }
    }

    private func export(_ note: GSTNote) {
        do {
            let data = try InvoicePDF.renderNote(invoiceID: invoice.id, note: note, in: snapshot, timeZone: calendar.timeZone)
            InvoicePDFExport.save(data, filename: note.number.replacingOccurrences(of: "/", with: "%2F"),
                                  demoDirectory: nil, validate: validate) { notice = $0 }
        } catch { notice = "Couldn’t create the note PDF. Check the original invoice." }
    }
}
