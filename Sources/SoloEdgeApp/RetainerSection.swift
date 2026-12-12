import Foundation
import LedgerCore
import SwiftUI

struct RetainerSection: View {
    let retainers: [Retainer]
    let save: (String, String, Int, Date, Date?) -> Bool

    @State private var amount = ""
    @State private var currency = "INR"
    @State private var months = 1
    @State private var startsAt = Date.now
    @State private var hasEnd = false
    @State private var endsAt = Date.now

    var body: some View {
        Section("Project retainers") {
            Text("Retainers track recurring run rate only. They do not create invoices or collect payments.")
                .foregroundStyle(.secondary)
            TextField("Amount per term", text: $amount)
            TextField("Retainer currency code", text: $currency)
            Picker("Term length", selection: $months) {
                Text("Monthly").tag(1)
                Text("Quarterly").tag(3)
                Text("Annually").tag(12)
            }
            DatePicker("Starts on", selection: $startsAt, displayedComponents: .date)
            Toggle("Set an end date", isOn: $hasEnd)
            if hasEnd {
                DatePicker("First inactive date", selection: $endsAt, displayedComponents: .date)
            }
            Button("Add Retainer") {
                let calendar = Calendar.current
                if save(amount, currency, months, calendar.startOfDay(for: startsAt),
                        hasEnd ? calendar.startOfDay(for: endsAt) : nil) {
                    amount = ""
                }
            }
            .disabled(amount.isEmpty || currency.isEmpty)
            ForEach(retainers, id: \.id) { retainer in
                LabeledContent("\(retainer.amountPerTerm.currency) \(retainer.amountPerTerm.decimalText)") {
                    VStack(alignment: .trailing) {
                        Text("Every \(retainer.monthsPerTerm) month(s)")
                        Text("Starts \(retainer.startsAt.formatted(date: .abbreviated, time: .omitted))")
                        if let end = retainer.endsAt {
                            Text("Inactive from \(end.formatted(date: .abbreviated, time: .omitted))")
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}
