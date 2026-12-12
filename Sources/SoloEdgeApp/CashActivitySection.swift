import Foundation
import LedgerCore
import SwiftUI

struct CashActivitySection: View {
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

        Section("Cash activity this month") {
            monthlySummary
            Text("Bank deposits minus recorded expenses. This is cash movement, not profit or recurring revenue.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var monthlySummary: some View {
        if let activity = currentCashActivity() {
            if activity.isEmpty {
                Text("No bank deposits or expenses recorded for this month.").foregroundStyle(.secondary)
            }
            ForEach(activity.keys.sorted(), id: \.self) { currency in
                if let amounts = activity[currency] {
                    LabeledContent(currency) {
                        VStack(alignment: .trailing) {
                            Text("Deposits: \(amounts.bankDeposits.description)")
                            Text("Expenses: \(amounts.expenses.description)")
                            Text("Net cash movement: \(amounts.net.description)").bold()
                        }
                        .monospacedDigit()
                    }
                }
            }
        } else {
            Text("The cash summary could not be calculated.").foregroundStyle(.secondary)
        }
    }

    private func currentCashActivity() -> [String: CashActivity]? {
        // One current calendar-month view; it isn't an all-time balance.
        guard let interval = try? ReportPeriod.month.interval(containing: .now, in: .current),
              let report = try? snapshot.reconciledLedger().report(interval) else { return nil }
        return report.cashActivity
    }
}
