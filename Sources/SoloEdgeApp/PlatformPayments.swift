import Foundation
import LedgerCore
import SwiftUI

struct PlatformReceiptForm: View {
    @Environment(\.calendar) private var accounting
    let currency: String
    let isDuplicate: (String, Date) -> Bool
    @State private var confirming = false
    let save: (String, String, String, String, String, Date) -> Bool

    @State private var platform = ""
    @State private var account = ""
    @State private var reference = ""
    @State private var gross = ""
    @State private var fee = ""
    @State private var date = Date.now

    private func record() {
        if save(platform, account, reference, gross, fee, accounting.startOfDay(for: date)) {
            reference = ""
            gross = ""
            fee = ""
        }
    }

    var body: some View {
        DisclosureGroup("Record a platform receipt") {
            TextField("Platform name", text: $platform)
            TextField("Platform account label", text: $account)
            TextField("Platform receipt reference", text: $reference)
            TextField("Gross receipt (\(currency))", text: $gross)
            TextField("Platform fee (\(currency), blank if none)", text: $fee)
            DatePicker("Platform receipt date", selection: $date, displayedComponents: .date)
            Button("Record Platform Receipt") {
                if isDuplicate(gross, date) { confirming = true } else { record() }
            }
            .confirmationDialog("Another payment has this date and amount. Record a separate payment?",
                                isPresented: $confirming) {
                Button("Record Separate Payment", action: record)
            }
            .disabled(platform.isEmpty || account.isEmpty || reference.isEmpty || gross.isEmpty)
            Text("This records invoice collection. It is not a bank deposit until you match a payout.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct PlatformSettlementSection: View {
    let correct: (LedgerEntry) -> Void
    @Environment(\.calendar) private var accounting
    let snapshot: LedgerSnapshot
    let matching: TransactionReference?
    let save: (PaymentSource, String, Set<TransactionReference>, String, String, Date) -> Bool

    private struct Group: Hashable {
        let source: PaymentSource
        let currency: String
    }

    @State private var group: Group?

    var body: some View {
        let invoices = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0.number ?? $0.id.uuidString) })
        if matching == nil {
            Section("Platform payouts") {
                if let pending = try? snapshot.reconciledLedger().unsettledReceipts {
                    payoutForm(pending, invoices: invoices)
                } else {
                    Text("Pending receipts could not be loaded.").foregroundStyle(.secondary)
                }
            }
        }
        if !snapshot.payouts.isEmpty {
            let index = Dictionary(uniqueKeysWithValues: snapshot.receipts.map { ($0.reference, $0) })
            Section("Recorded payouts") {
                ForEach(snapshot.payouts.filter { matching == nil || $0.reference == matching }
                    .sorted { $0.depositedAt > $1.depositedAt }, id: \.reference) { payout in
                    DisclosureGroup {
                        let rows = payout.receiptReferences.compactMap { index[$0] }
                            .sorted { $0.reference.externalID < $1.reference.externalID }
                        if let breakdown = try? PayoutBreakdown(receipts: rows) {
                            SettlementTotals(summary: breakdown, deposit: payout.bankAmount)
                        } else {
                            Text("The combined totals cannot be displayed exactly. Review the individual receipts.")
                        }
                        ForEach(rows, id: \.reference) { receipt in
                            ReceiptDetails(receipt: receipt, invoice: invoices[receipt.invoiceID]).textSelection(.enabled)
                        }
                        Button("Correct or Reverse Payout…") { correct(.payout(payout)) }
                    } label: {
                        LabeledContent {
                            Text("\(payout.bankAmount.currency) \(payout.bankAmount.decimalText)").monospacedDigit()
                        } label: {
                            Text(payout.reference.externalID)
                            Text("\(payout.reference.source.platform) · \(payout.reference.source.account) · \(payout.depositedAt.accountingDate(accounting))")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func payoutForm(_ pending: [ClientReceipt], invoices: [UUID: String]) -> some View {
        let groups = Dictionary(grouping: pending) { Group(source: $0.reference.source, currency: $0.gross.currency) }
        let choices = groups.keys.sorted {
            ($0.source.platform, $0.source.account, $0.currency) < ($1.source.platform, $1.source.account, $1.currency)
        }
        if choices.isEmpty {
            Text("No platform receipts waiting to be matched.").foregroundStyle(.secondary)
        } else {
            Picker("Payout account and currency", selection: Binding(
                get: { group.flatMap { groups[$0] == nil ? nil : $0 } },
                set: { group = $0 }
            )) {
                Text("Choose account").tag(nil as Group?)
                ForEach(choices, id: \.self) { key in
                    Text("\(key.source.platform) · \(key.source.account) · \(key.currency)").tag(Optional(key))
                }
            }
            if let group, let rows = groups[group] {
                PayoutEditor(rows: rows, invoices: invoices, save: save)
                    .id(group)
            }
        }
    }
}

private struct ReceiptDetails: View {
    @Environment(\.calendar) private var calendar
    let receipt: ClientReceipt
    let invoice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(receipt.reference.externalID).fontWeight(.medium)
            Text("Invoice \(invoice ?? receipt.invoiceID.uuidString) · \(receipt.receivedAt.accountingDate(calendar))")
                .font(.callout).foregroundStyle(.secondary)
            Text("\(receipt.gross.currency) \(receipt.gross.decimalText) gross · \(receipt.fee?.decimalText ?? "0") fee · \(receipt.net.description) net")
                .monospacedDigit()
        }
    }
}

private struct SettlementTotals: View {
    let summary: PayoutBreakdown
    let deposit: Money?

    var body: some View {
        LabeledContent("Gross receipts", value: "\(summary.currency) \(summary.gross.description)")
        LabeledContent("Platform fees", value: "\(summary.currency) \(summary.fees.description)")
        LabeledContent("Expected net", value: "\(summary.currency) \(summary.net.description)").fontWeight(.semibold)
        if let deposit {
            LabeledContent("Bank deposit", value: "\(deposit.currency) \(deposit.decimalText)")
            if deposit.currency != summary.currency {
                if let rate = summary.effectiveRate(for: deposit) {
                    let formatted = rate.formatted(.number.precision(.significantDigits(1...8)))
                    LabeledContent("Effective rate", value: "1 \(summary.currency) ≈ \(formatted) \(deposit.currency)")
                    Text("Calculated from the entered deposit and net proceeds. Conversion costs may be included.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("The effective rate is outside the display range.")
                }
            } else if let difference = try? summary.difference(for: deposit) {
                if difference == 0 {
                    Label("Deposit matches the expected net", systemImage: "checkmark.circle")
                } else {
                    Label("Deposit is \(summary.currency) \(abs(difference).description) \(difference > 0 ? "above" : "below") the expected net.",
                          systemImage: "exclamationmark.triangle")
                }
            } else {
                Text("The difference cannot be calculated exactly.")
            }
        }
    }
}

private struct PayoutEditor: View {
    @Environment(\.calendar) private var accounting
    let rows: [ClientReceipt]
    let invoices: [UUID: String]
    let save: (PaymentSource, String, Set<TransactionReference>, String, String, Date) -> Bool

    @State private var selected: Set<TransactionReference> = []
    @State private var reference = ""
    @State private var bankAmount = ""
    @State private var bankCurrency = ""
    @State private var date = Date.now
    @State private var confirming = false

    var body: some View {
        ForEach(rows, id: \.reference) { receipt in
            Toggle(isOn: selection(receipt.reference)) {
                ReceiptDetails(receipt: receipt, invoice: invoices[receipt.invoiceID])
            }
            .toggleStyle(.checkbox)
        }
        let chosen = rows.filter { selected.contains($0.reference) }
        if !selected.isEmpty {
            if chosen.count == selected.count, let summary = try? PayoutBreakdown(receipts: chosen) {
                entry(summary)
            } else {
                Text("These receipts cannot be combined exactly. Review the selection and amounts.")
            }
        } else {
            Text("Select the receipts included in the bank deposit.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func entry(_ summary: PayoutBreakdown) -> some View {
        let deposit = try? Money(exactText: bankAmount, currency: bankCurrency)
        let day = summary.depositDate(on: date, calendar: accounting)
        TextField("Platform payout reference", text: $reference)
        TextField("Actual bank deposit amount", text: $bankAmount)
        TextField("Bank deposit currency code", text: $bankCurrency)
        DatePicker("Bank deposit date", selection: $date, displayedComponents: .date)
        if day == nil {
            Text("Choose a date on or after the latest receipt (\(summary.latestReceipt.accountingDate(accounting))).")
                .foregroundStyle(.secondary)
        }
        if deposit == nil, !bankAmount.isEmpty, !bankCurrency.isEmpty {
            Text("Enter a positive decimal amount and a valid currency code such as INR.")
        }
        SettlementTotals(summary: summary, deposit: deposit)
        Button("Review Payout…") { confirming = true }
            .disabled(reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || deposit == nil ||
                      day == nil || (deposit?.currency == summary.currency && deposit?.amount != summary.net))
            .confirmationDialog("Record payout \(reference)?", isPresented: $confirming) {
                Button("Record Payout") {
                    if let day, save(summary.source, reference, selected, bankAmount, bankCurrency, day) {
                        selected = []
                        reference = ""
                        bankAmount = ""
                    }
                }
            } message: {
                Text("\(summary.source.platform) · \(summary.source.account) · \(selected.count) receipts\nExpected net \(summary.currency) \(summary.net.description)\nBank deposit \(deposit?.currency ?? "") \(deposit?.decimalText ?? "") on \(date.accountingDate(accounting))\nThis updates local bank totals. No money moves.")
            }
    }

    private func selection(_ reference: TransactionReference) -> Binding<Bool> {
        Binding(get: { selected.contains(reference) }, set: { enabled in
            if enabled { selected.insert(reference) } else { selected.remove(reference) }
        })
    }
}
