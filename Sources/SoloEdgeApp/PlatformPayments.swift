import Foundation
import LedgerCore
import SwiftUI

struct PlatformReceiptForm: View {
    let currency: String
    let save: (String, String, String, String, String, Date) -> Bool

    @State private var platform = ""
    @State private var account = ""
    @State private var reference = ""
    @State private var gross = ""
    @State private var fee = ""
    @State private var date = Date.now

    var body: some View {
        DisclosureGroup("Record a platform receipt") {
            TextField("Platform name", text: $platform)
            TextField("Platform account label", text: $account)
            TextField("Platform receipt reference", text: $reference)
            TextField("Gross receipt (\(currency))", text: $gross)
            TextField("Platform fee (\(currency), blank if none)", text: $fee)
            DatePicker("Platform receipt date", selection: $date, displayedComponents: .date)
            Button("Record Platform Receipt") {
                if save(platform, account, reference, gross, fee, Calendar.current.startOfDay(for: date)) {
                    reference = ""
                    gross = ""
                    fee = ""
                }
            }
            .disabled(platform.isEmpty || account.isEmpty || reference.isEmpty || gross.isEmpty)
            Text("This records invoice collection. It is not a bank deposit until you match a payout.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

struct PlatformSettlementSection: View {
    let snapshot: LedgerSnapshot
    let save: (PaymentSource, String, Set<TransactionReference>, String, String, Date) -> Bool

    @State private var source: PaymentSource?
    @State private var selected: Set<TransactionReference> = []
    @State private var reference = ""
    @State private var bankAmount = ""
    @State private var bankCurrency = "INR"
    @State private var date = Date.now

    var body: some View {
        Section("Platform payouts") {
            if let pending = try? snapshot.reconciledLedger().unsettledReceipts {
                payoutForm(pending)
            } else {
                Text("Pending receipts could not be loaded.").foregroundStyle(.secondary)
            }
            if !snapshot.payouts.isEmpty {
                DisclosureGroup("Recent recorded payouts") {
                    ForEach(snapshot.payouts.sorted { $0.depositedAt > $1.depositedAt }.prefix(10), id: \.reference) { payout in
                        LabeledContent(payout.reference.externalID,
                                       value: "\(payout.bankAmount.currency) \(payout.bankAmount.decimalText)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func payoutForm(_ pending: [ClientReceipt]) -> some View {
        let sources = Set(pending.map(\.reference.source)).sorted {
            ($0.platform, $0.account) < ($1.platform, $1.account)
        }
        if sources.isEmpty {
            Text("No platform receipts waiting to be matched.").foregroundStyle(.secondary)
        } else {
            Picker("Payout platform account", selection: $source) {
                Text("Choose account").tag(nil as PaymentSource?)
                ForEach(sources, id: \.self) { source in
                    Text("\(source.platform) · \(source.account)").tag(Optional(source))
                }
            }
            .onChange(of: source) { selected = [] }
            if let source, sources.contains(source) {
                ForEach(pending.filter { $0.reference.source == source }, id: \.reference) { receipt in
                    Toggle(isOn: selection(receipt.reference)) {
                        VStack(alignment: .leading) {
                            Text(receipt.reference.externalID)
                            Text("\(receipt.gross.currency) \(receipt.gross.decimalText) gross · \(receipt.net.description) net")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                TextField("Platform payout reference", text: $reference)
                TextField("Actual bank deposit amount", text: $bankAmount)
                TextField("Bank deposit currency code", text: $bankCurrency)
                DatePicker("Bank deposit date", selection: $date, displayedComponents: .date)
                Button("Record Payout") {
                    if save(source, reference, selected, bankAmount, bankCurrency, Calendar.current.startOfDay(for: date)) {
                        selected = []
                        reference = ""
                        bankAmount = ""
                    }
                }
                .disabled(selected.isEmpty || reference.isEmpty || bankAmount.isEmpty || bankCurrency.isEmpty)
                Text("Match receipts from one account and currency. Enter the amount and currency actually deposited.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selection(_ reference: TransactionReference) -> Binding<Bool> {
        Binding(get: { selected.contains(reference) }, set: { enabled in
            if enabled { selected.insert(reference) } else { selected.remove(reference) }
        })
    }
}
