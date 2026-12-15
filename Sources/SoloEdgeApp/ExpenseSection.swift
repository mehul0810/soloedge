import Foundation
import LedgerCore
import SwiftUI

struct ExpenseEntry: Identifiable {
    let id = UUID()
    let previous: Expense?
    var amount = ""
    var currency = "INR"
    var memo = ""
    var category: ExpenseCategory?
    var cadence: ExpenseCadence?
    var receipt: ExpenseReceipt?
    var date = Date.now

    init(previous: Expense? = nil, due: Date = .now) {
        self.previous = previous
        date = due
        if let previous {
            amount = previous.money.decimalText
            currency = previous.money.currency
            memo = previous.memo ?? ""
            category = previous.category
            cadence = previous.schedule?.cadence
        }
    }
}

struct ExpenseSection: View {
    @Environment(\.calendar) private var calendar
    let correct: (LedgerEntry) -> Void
    let snapshot: LedgerSnapshot
    let matching: UUID?
    let message: (any Error) -> String
    let save: (ExpenseEntry) throws -> Void
    @State private var entry: ExpenseEntry?
    @State private var search = ""
    @State private var category = ""
    @State private var byMonth = false
    @State private var month = Date.now

    private var filtered: [Expense] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.expenses.filter { expense in
            if let matching { return expense.id == matching }
            let info = [expense.memo ?? "", expense.categoryName, expense.money.currency,
                        expense.money.decimalText, expense.date.accountingDate(calendar)].joined(separator: " ")
            return (category.isEmpty || expense.categoryName == category) &&
                (!byMonth || calendar.isDate(expense.date, equalTo: month, toGranularity: .month)) &&
                (query.isEmpty || info.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let items = filtered
        Section("Business expenses") {
            Button("New Expense…", systemImage: "plus") { entry = ExpenseEntry() }.buttonStyle(.borderedProminent)
            if matching == nil && !snapshot.expenses.isEmpty {
                TextField("Search notes, categories, dates or amounts", text: $search)
                Picker("Category", selection: $category) {
                    Text("All categories").tag("")
                    Text("Uncategorized").tag("Uncategorized")
                    ForEach(ExpenseCategory.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }
                Toggle("Filter by month", isOn: $byMonth)
                if byMonth { DatePicker("Date in month", selection: $month, displayedComponents: .date) }
            }
        }
        .sheet(item: $entry) { item in
            ExpenseEditor(entry: item, upgrade: !snapshot.requiresExpenseFormat, message: message) { value in
                try save(value)
                search = ""
                category = ""
                byMonth = false
                entry = nil
            }
        }
        if matching == nil {
            recurring
            if !items.isEmpty { spending(items) }
        }
        Section("Expense history · \(items.count)") {
            if items.isEmpty {
                Text(snapshot.expenses.isEmpty ? "No expenses recorded." : "No expenses match these filters.")
                    .foregroundStyle(.secondary)
            }
            ForEach(items.sorted { $0.date > $1.date }, id: \.id) { expense in
                DisclosureGroup {
                    LabeledContent("Category", value: expense.categoryName)
                    if let plan = expense.schedule {
                        LabeledContent("Repeat interval", value: plan.cadence.label)
                    }
                    if let id = expense.receiptID, let file = snapshot.expenseReceipts.first(where: { $0.id == id }) {
                        LabeledContent("Receipt", value: file.name)
                        SaveReceiptButton(file: file).id(id)
                    }
                    Button("Correct or Reverse Expense…") { correct(.expense(expense)) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(expense.memo ?? expense.categoryName)
                            Text(expense.date.accountingDate(calendar)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if expense.receiptID != nil { Image(systemName: "paperclip").accessibilityLabel("Receipt attached") }
                        Text("\(expense.money.currency) \(expense.money.decimalText)").monospacedDigit()
                    }
                }
            }
        }
    }

    @ViewBuilder private var recurring: some View {
        let upcoming = snapshot.latestRecurringExpenses.compactMap { item -> (Expense, Date)? in
            guard let due = item.schedule?.nextDate(in: calendar) else { return nil }
            return (item, due)
        }.sorted { $0.1 < $1.1 }
        if !upcoming.isEmpty {
            Section("Recurring expenses · all schedules") {
                Text("Review each occurrence before recording it. No automatic charges or entries.").foregroundStyle(.secondary)
                ForEach(upcoming, id: \.0.id) { item, date in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.memo ?? item.categoryName)
                            Text("\(date.accountingDate(calendar)) · \(item.money.currency) \(item.money.decimalText)")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Review Next…") { entry = ExpenseEntry(previous: item, due: date) }
                        Button("Manage…") { correct(.expense(item)) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func spending(_ items: [Expense]) -> some View {
        Section("Spending by category") {
            if let totals = try? snapshot.categoryTotals(for: items) {
                ForEach(totals.keys.sorted(), id: \.self) { code in
                    let rows = totals[code] ?? [:]
                    ForEach(rows.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: "\(code) \(rows[key, default: 0])").monospacedDigit()
                    }
                }
            } else {
                Text("The filtered amounts cannot be added exactly. Narrow the date range.")
            }
        }
    }
}

extension ExpenseCadence {
    var label: String {
        switch self {
        case .monthly: "Monthly"
        case .quarterly: "Quarterly"
        case .yearly: "Annually"
        }
    }
}

private struct ExpenseEditor: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State var entry: ExpenseEntry
    let upgrade: Bool
    let message: (any Error) -> String
    let save: (ExpenseEntry) throws -> Void
    @State private var failure: String?
    @State private var discarding = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(entry.previous == nil ? "New expense" : "Review next occurrence") {
                    TextField("Expense amount", text: $entry.amount)
                    TextField("Expense currency code", text: $entry.currency)
                    TextField("Expense note (optional)", text: $entry.memo)
                    CategoryPicker(category: $entry.category)
                    DatePicker("Expense date", selection: $entry.date, displayedComponents: .date)
                    if let previous = entry.previous {
                        Text("Review the actual charge. Changing its date leaves the original schedule in place. The previous receipt is not copied.")
                        if let due = previous.schedule?.nextDate(in: calendar) {
                            LabeledContent("Scheduled date", value: due.accountingDate(calendar))
                        }
                    } else {
                        Picker("Repeat", selection: $entry.cadence) {
                            Text("Once").tag(nil as ExpenseCadence?)
                            ForEach(ExpenseCadence.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                        }
                    }
                    if entry.cadence != nil {
                        Text("Each later expense requires confirmation.").foregroundStyle(.secondary)
                    }
                }
                Section("Attachment") { ExpenseReceiptControl(file: $entry.receipt) }
                if upgrade && (entry.category != nil || entry.receipt != nil || entry.cadence != nil) {
                    Text("Saving upgrades this ledger to format 4. Make a private backup first if you need an older build.")
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("Cancel") {
                    if !entry.amount.isEmpty || !entry.memo.isEmpty || entry.receipt != nil { discarding = true }
                    else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                    .confirmationDialog("Discard this entry?", isPresented: $discarding) {
                        Button("Discard Entry", role: .destructive) { dismiss() }
                    }
                Spacer()
                Button("Record Expense") {
                    do {
                        var value = entry
                        value.date = calendar.startOfDay(for: entry.date)
                        try save(value)
                    } catch { failure = message(error) }
                }.keyboardShortcut(.defaultAction).disabled(entry.amount.isEmpty || entry.currency.isEmpty)
            }.padding()
        }
        .frame(width: 540, height: 580)
        .interactiveDismissDisabled()
        .alert("Could not record expense", isPresented: Binding(get: { failure != nil },
               set: { if !$0 { failure = nil } })) { Button("OK") { failure = nil } } message: { Text(failure ?? "") }
    }
}
