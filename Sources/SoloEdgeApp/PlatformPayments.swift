import Foundation
import LedgerCore
import SwiftUI

struct PlatformReceiptForm: View {
    @Binding var entry: PaymentEntry
    @Environment(\.calendar) private var accounting
    let currency: String
    let isDuplicate: (String, Date) -> Bool
    @State private var confirming = false
    let save: (String, String, String, String, String, Date) -> Bool

    private func record() {
        if save(entry.platform, entry.account, entry.platformReference, entry.gross, entry.fee, accounting.startOfDay(for: entry.date)) {
            entry.platformReference = ""
            entry.gross = ""
            entry.fee = ""
        }
    }

    var body: some View {
        DisclosureGroup("Record a platform receipt") {
            TextField("Platform name", text: $entry.platform)
            TextField("Platform account label", text: $entry.account)
            TextField("Platform receipt reference", text: $entry.platformReference)
            TextField("Gross receipt (\(currency))", text: $entry.gross)
            TextField("Platform fee (\(currency), blank if none)", text: $entry.fee)
            DatePicker("Platform receipt date", selection: $entry.date, displayedComponents: .date)
            Button("Record Platform Receipt") {
                if isDuplicate(entry.gross, entry.date) { confirming = true } else { record() }
            }
            .buttonStyle(.studioPrimary)
            .confirmationDialog("Another payment has this date and amount. Record a separate payment?",
                                isPresented: $confirming) {
                Button("Record Separate Payment", action: record)
            }
            .disabled(entry.platform.isEmpty || entry.account.isEmpty || entry.platformReference.isEmpty || entry.gross.isEmpty)
            Text("This records collection against the invoice. Match a payout to include it in bank deposits.")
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
    @State private var query = ""
    @State private var pendingGroup: Group?
    @State private var switching = false
    @State private var editing = false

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
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let records = snapshot.payouts.filter { payout in
                if let matching { return payout.reference == matching }
                let ref = payout.reference
                return term.isEmpty || [ref.externalID, ref.source.platform, ref.source.account, payout.bankAmount.currency,
                    payout.bankAmount.amount.displayAmount, payout.bankAmount.decimalText].contains {
                    $0.localizedCaseInsensitiveContains(term)
                } || payout.receiptReferences.contains { $0.externalID.localizedCaseInsensitiveContains(term) }
            }.sorted { $0.depositedAt > $1.depositedAt }
            if matching == nil {
                Section {
                    TransactionSearch(prompt: "Find a payout, account, receipt or amount", query: $query)
                    if records.isEmpty {
                        Text("No matching payouts.").foregroundStyle(.secondary)
                        Button("Clear Search") { query = "" }.buttonStyle(.studioLink)
                    }
                }
            }
            TransactionHistory(title: "Recorded payouts", records: records, id: \.reference, match: matching) { payout in
                let count = payout.receiptReferences.count
                let source = payout.reference.source
                return TransactionSummary(date: payout.depositedAt, title: source.platform + " · " + source.account,
                                          subtitle: payout.reference.externalID, money: payout.bankAmount,
                                          status: count == 1 ? "1 receipt" : "\(count) receipts")
            } detail: { payout in
                let rows = payout.receiptReferences.compactMap { index[$0] }
                    .sorted { $0.reference.externalID < $1.reference.externalID }
                LabeledContent("Payout reference", value: payout.reference.externalID).textSelection(.enabled)
                if let breakdown = try? PayoutBreakdown(receipts: rows) {
                    SettlementTotals(summary: breakdown, deposit: payout.bankAmount).monospacedDigit()
                } else {
                    Text("The combined totals cannot be displayed exactly. Review the individual receipts.")
                }
                ForEach(rows, id: \.reference) { receipt in
                    ReceiptDetails(receipt: receipt, invoice: invoices[receipt.invoiceID]).textSelection(.enabled)
                }
                Button("Correct or Reverse Payout…") { correct(.payout(payout)) }.buttonStyle(.studioLink)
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
                set: { next in
                    if editing && next != group {
                        pendingGroup = next
                        switching = true
                    } else {
                        group = next
                    }
                }
            )) {
                Text("Choose account").tag(nil as Group?)
                ForEach(choices, id: \.self) { key in
                    Text("\(key.source.platform) · \(key.source.account) · \(key.currency)").tag(Optional(key))
                }
            }
            .controlSize(.large)
            .confirmationDialog("Discard the unfinished payout and switch accounts?", isPresented: $switching) {
                Button("Discard Payout", role: .destructive) {
                    editing = false
                    group = pendingGroup
                }
                Button("Cancel", role: .cancel) {}
            }
            if let group, let rows = groups[group] {
                PayoutEditor(rows: rows, invoices: invoices, save: save, editing: $editing)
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
            Text(receipt.reference.externalID).font(.system(size: 14, weight: .semibold))
            Text("Invoice \(invoice ?? receipt.invoiceID.uuidString) · \(receipt.receivedAt.accountingDate(calendar))")
                .font(.callout).foregroundStyle(.secondary)
            Text("\(receipt.gross.currency) \(receipt.gross.amount.displayAmount) gross · \((receipt.fee?.amount ?? 0).displayAmount) fee · \(receipt.net.displayAmount) net")
                .monospacedDigit()
        }.padding(.vertical, 5)
    }
}

private struct SettlementTotals: View {
    let summary: PayoutBreakdown
    let deposit: Money?

    var body: some View {
        LabeledContent("Gross receipts", value: "\(summary.currency) \(summary.gross.displayAmount)")
        LabeledContent("Platform fees", value: "\(summary.currency) \(summary.fees.displayAmount)")
        LabeledContent("Expected net", value: "\(summary.currency) \(summary.net.displayAmount)").font(.system(size: 16, weight: .semibold))
        if let deposit {
            LabeledContent("Bank deposit", value: "\(deposit.currency) \(deposit.amount.displayAmount)")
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
                    TransactionBadge(text: "Deposit matches the expected net", tone: .complete)
                } else {
                    Label("Deposit is \(summary.currency) \(abs(difference).displayAmount) \(difference > 0 ? "above" : "below") the expected net.",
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

    @Binding var editing: Bool
    @State private var selected: Set<TransactionReference> = []
    @State private var reference = ""
    @State private var bankAmount = ""
    @State private var bankCurrency = ""
    @State private var date = Date.now
    @State private var confirming = false
    @State private var changedDate = false

    private var hasChanges: Bool {
        !selected.isEmpty || !reference.isEmpty || !bankAmount.isEmpty || !bankCurrency.isEmpty || changedDate
    }

    var body: some View {
        TextField("Platform payout reference", text: $reference)
        TextField("Actual bank deposit amount", text: $bankAmount)
        TextField("Bank deposit currency code", text: $bankCurrency)
        DatePicker("Bank deposit date", selection: Binding(get: { date }, set: {
            date = $0
            changedDate = true
        }), displayedComponents: .date)
        if selected.isEmpty, let deposit = try? Money(exactText: bankAmount, currency: bankCurrency),
           let matches = try? PayoutBreakdown.suggestion(pending: rows, deposit: deposit, on: date, calendar: accounting) {
            Button("Select \(matches.count) matching receipts for review") { selected = matches }.buttonStyle(.studioLink)
            Text("Matches by deposit date and net amount for one receipt, a pair or the full group. Check references against the statement.")
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            Text("Receipts").font(.headline)
            Text("\(selected.count) of \(rows.count) selected").foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button(selected.count == rows.count ? "Clear Selection" : "Select All") {
                selected = selected.count == rows.count ? [] : Set(rows.map(\.reference))
            }.buttonStyle(.studioLink)
        }
        .onChange(of: hasChanges, initial: true) { editing = hasChanges }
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
        if day == nil {
            Text("Choose a date on or after the latest receipt (\(summary.latestReceipt.accountingDate(accounting))).")
                .foregroundStyle(.secondary)
        }
        if deposit == nil, !bankAmount.isEmpty, !bankCurrency.isEmpty {
            Text("Enter a positive decimal amount and a valid currency code such as INR.")
        }
        SettlementTotals(summary: summary, deposit: deposit).monospacedDigit()
        Button("Review Payout…") { confirming = true }
            .buttonStyle(.studioPrimary)
            .disabled(reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || deposit == nil ||
                      day == nil || (deposit?.currency == summary.currency && deposit?.amount != summary.net))
            .confirmationDialog("Record payout \(reference)?", isPresented: $confirming) {
                Button("Record Payout") {
                    if let day, save(summary.source, reference, selected, bankAmount, bankCurrency, day) {
                        editing = false
                        selected = []
                        reference = ""
                        bankAmount = ""
                        bankCurrency = ""
                        date = .now
                        changedDate = false
                    }
                }
            } message: {
                Text("\(summary.source.platform) · \(summary.source.account) · \(selected.count) receipts\nExpected net \(summary.currency) \(summary.net.displayAmount)\nBank deposit \(deposit?.currency ?? "") \(deposit?.decimalText ?? "") on \(date.accountingDate(accounting))\nThis updates local bank totals. No money moves.")
            }
    }

    private func selection(_ reference: TransactionReference) -> Binding<Bool> {
        Binding(get: { selected.contains(reference) }, set: { enabled in
            if enabled { selected.insert(reference) } else { selected.remove(reference) }
        })
    }
}
