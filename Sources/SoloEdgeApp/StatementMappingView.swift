import LedgerCore
import SwiftUI

struct StatementMappingView: View {
    let statement: MappedStatement
    let provider: PaymentProvider
    let account: String
    let back: () -> Void
    let review: (ProviderBatch) throws -> Void
    @State private var mapping: StatementMapping
    @State private var issue: String?
    @Environment(\.calendar) private var calendar

    init(statement: MappedStatement, provider: PaymentProvider, account: String,
         back: @escaping () -> Void, review: @escaping (ProviderBatch) throws -> Void) {
        self.statement = statement
        self.provider = provider
        self.account = account
        self.back = back
        self.review = review
        _mapping = State(initialValue: statement.suggested)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(provider.rawValue) · \(account) · \(statement.rowCount) rows").font(.headline)
            Form {
                Section("Payment columns") {
                    field("Transaction reference", $mapping.reference)
                    field("Gross received", $mapping.gross)
                    field("Fee", $mapping.fee, empty: "No fee")
                        .onChange(of: mapping.fee) { mapping.allowBlankFees = false; mapping.negativeFees = false }
                    if mapping.fee != nil {
                        Toggle("I verified that blank fees mean zero", isOn: $mapping.allowBlankFees)
                        Toggle("Fees are negative in this file", isOn: $mapping.negativeFees)
                    }
                    field("Currency", $mapping.currency, empty: "One currency for all rows")
                    if mapping.currency == nil { TextField("Currency code", text: $mapping.currencyCode, prompt: Text("USD")) }
                    field("Payment date", $mapping.received)
                    Picker("Date format", selection: $mapping.dateFormat) {
                        ForEach(StatementDateFormat.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Section("Incoming payments only") {
                    field("Status", $mapping.status, empty: "Include every row")
                        .onChange(of: mapping.status) { mapping.includedStatuses = [] }
                    if let status = mapping.status {
                        let statuses = statement.values(in: status)
                        Text("Select only paid statuses. Check refunds and reversals separately.")
                        if statuses.isEmpty { Text("Choose a status column with up to 64 short, distinct labels.") }
                        ForEach(statuses, id: \.self) { value in
                            Toggle(value.isEmpty ? "(Missing status)" : value, isOn: Binding(get: { mapping.includedStatuses.contains(value) }, set: { include in
                                if include { mapping.includedStatuses.insert(value) }
                                else { mapping.includedStatuses.remove(value) }
                            }))
                        }
                    } else {
                        Text("Exclude payouts, refunds, transfers, test orders and conversions from the file before continuing.")
                    }
                }
            }.studioForm()
            if let issue { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Back", action: back).buttonStyle(.studioSecondary)
                Spacer()
                Button("Match payments") {
                    do {
                        let batch = try statement.batch(mapping: mapping, provider: provider, account: account, zone: calendar.timeZone)
                        guard !batch.payments.isEmpty else {
                            issue = "No payments matched. Check the selected statuses."
                            return
                        }
                        try review(batch)
                    } catch { issue = (error as? LocalizedError)?.errorDescription ?? "Check the selected columns, amounts and dates." }
                }.buttonStyle(.studioPrimary)
            }
        }
    }

    private func field(_ title: String, _ selection: Binding<Int?>, empty: String = "Choose a column") -> some View {
        Picker(title, selection: selection) {
            Text(empty).tag(nil as Int?)
            ForEach(statement.headers.indices, id: \.self) { column in
                Text(statement.headers[column]).tag(Optional(column))
            }
        }
    }
}
