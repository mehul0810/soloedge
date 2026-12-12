import Foundation
import LedgerCore
import SwiftUI

struct ExpenseSection: View {
    let snapshot: LedgerSnapshot
    let saveExpense: (String, String, Date, String) -> Bool

    @State private var amount = ""
    @State private var currency = "INR"
    @State private var memo = ""
    @State private var date = Date.now

    var body: some View {
        Section("Business expenses") {
            TextField("Expense amount", text: $amount)
            TextField("Expense currency code", text: $currency)
            TextField("Expense note (optional)", text: $memo)
            DatePicker("Expense date", selection: $date, displayedComponents: .date)
            Button("Record Expense") {
                if saveExpense(amount, currency, Calendar.current.startOfDay(for: date), memo) {
                    amount = ""
                    memo = ""
                }
            }
            .disabled(amount.isEmpty || currency.isEmpty)
            ForEach(snapshot.expenses.sorted { $0.date > $1.date }.prefix(10), id: \.id) { expense in
                LabeledContent(expense.memo ?? "Expense") {
                    VStack(alignment: .trailing) {
                        Text("\(expense.money.currency) \(expense.money.decimalText)").monospacedDigit()
                        Text(expense.date.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
