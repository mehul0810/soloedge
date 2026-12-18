import Foundation
import LedgerCore
import SwiftUI

struct ExpenseEntry: Identifiable {
    let id = UUID()
    let previous: Expense?
    var amount = ""
    var currency = "INR"
    var memo = ""
    var vendor = ""
    var projectID: UUID?
    var includedGST = ""
    var category: ExpenseCategory?
    var cadence: ExpenseCadence?
    var receipt: ExpenseReceipt?
    var date = Date.now

    init(copying source: Expense) {
        self.init()
        amount = source.money.decimalText
        currency = source.money.currency
        vendor = source.vendor ?? ""
        projectID = source.projectID
        memo = source.memo ?? ""
        category = source.category
        includedGST = source.includedGST?.decimalText ?? ""
    }

    init(previous: Expense? = nil, due: Date = .now) {
        self.previous = previous
        date = due
        if let previous {
            amount = previous.money.decimalText
            currency = previous.money.currency
            includedGST = previous.includedGST?.decimalText ?? ""
            vendor = previous.vendor ?? ""
            projectID = previous.projectID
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
    var fiscalMonth = 4
    var openRenewals: Binding<Bool>? = nil
    let addExpense: () -> Void
    @State private var entry: ExpenseEntry?
    @State private var search = ""
    @State private var category = ""
    @State private var currency = ""
    @State private var period: ReportPeriod? = .month
    @State private var anchor = Date.now
    @State private var selection: UUID?
    @State private var oldestFirst = false
    @State private var breakdown = false
    @State private var schedules = false
    @State private var softwareOnly = false
    @State private var datePopover = false

    private var interval: DateInterval? {
        guard matching == nil, let period else { return nil }
        return try? period.interval(containing: anchor, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
    }

    private var subtitle: String {
        guard matching == nil else { return "Search result" }
        guard let interval else { return "All dates" }
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        if period == .month { return interval.start.formatted(style.month(.wide).year()) }
        let first = interval.start.formatted(style.month(.abbreviated).year())
        let last = interval.end.addingTimeInterval(-1).formatted(style.month(.abbreviated).year())
        return first + " – " + last
    }

    private var filtered: [Expense] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = interval
        return snapshot.expenses.filter { expense in
            if let matching { return expense.id == matching }
            if let range, expense.date < range.start || expense.date >= range.end { return false }
            guard category.isEmpty || expense.categoryName == category else { return false }
            if query.isEmpty { return true }
            let info = [expense.vendor ?? "", expense.memo ?? "", expense.categoryName, expense.money.currency,
                        expense.money.decimalText, expense.money.amount.displayAmount, expense.date.accountingDate(calendar)].joined(separator: " ")
            return info.localizedCaseInsensitiveContains(query)
        }
    }

    private var upcoming: [(Expense, Date)] {
        snapshot.latestRecurringExpenses.compactMap { item -> (Expense, Date)? in
            guard let due = item.schedule?.nextDate(in: calendar) else { return nil }
            return (item, due)
        }.sorted { $0.1 < $1.1 }
    }

    private func reset() {
        search = ""
        category = ""
        currency = ""
        period = nil
        selection = nil
    }

    var body: some View {
        let matches = filtered
        let codes = Set(matches.map { $0.money.currency }).sorted()
        let code = codes.contains(currency) ? currency : codes.first ?? ""
        let items = matches.filter { $0.money.currency == code }.sorted {
            oldestFirst ? $0.date < $1.date : $0.date > $1.date
        }
        let chosen = items.first { $0.id == selection } ?? items.first
        VStack(spacing: 0) {
            StudioHeader(title: "Expenses", subtitle: subtitle) {
                if matching == nil { periodPicker }
                Button("Add expense", action: addExpense).buttonStyle(.studioPrimary)
            }
            GeometryReader { proxy in
                let split = proxy.size.width >= 830
                HStack(alignment: .top, spacing: 0) {
                    if split || selection == nil || chosen == nil {
                        VStack(spacing: 0) {
                            if matching == nil {
                                filters(codes: codes, code: code, items: items)
                            }
                            if items.isEmpty {
                                ContentUnavailableView {
                                    Text(snapshot.expenses.isEmpty ? "No expenses yet" : "No matching expenses")
                                } description: {
                                    Text(snapshot.expenses.isEmpty ? "Add an expense to track your spending here." : "Try another date or clear your filters.")
                                } actions: {
                                    if !snapshot.expenses.isEmpty && matching == nil {
                                        Button("Clear filters", action: reset).buttonStyle(.studioLink)
                                    }
                                }
                            } else {
                                ExpenseTotals(items: items, code: code)
                                Divider()
                                ExpenseTable(items: items, code: code, selected: split ? chosen?.id : nil,
                                             oldestFirst: $oldestFirst, select: { selection = $0 })
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let chosen, split || selection != nil {
                        if split { Divider() }
                        ExpenseInspector(expense: chosen,
                                         receipt: snapshot.expenseReceipts.first { $0.id == chosen.receiptID },
                                         project: snapshot.projects.first { $0.id == chosen.projectID }?.name,
                                         compact: !split, close: { selection = nil },
                                         correct: { correct(.expense(chosen)) },
                                         duplicate: { entry = ExpenseEntry(copying: chosen) })
                            .id(chosen.id)
                            .frame(width: split ? min(330, max(248, proxy.size.width * 0.27)) : nil)
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .onChange(of: openRenewals?.wrappedValue, initial: true) {
            if openRenewals?.wrappedValue == true {
                schedules = true
                openRenewals?.wrappedValue = false
            }
        }
        .onChange(of: matching, initial: true) { previous, current in
            if previous != nil && current == nil { reset() }
            selection = current
        }
        .onChange(of: items.map(\.id)) {
            if let selection, !items.contains(where: { $0.id == selection }) { self.selection = nil }
        }
        .onChange(of: snapshot.expenses.count) { before, after in
            if after > before, let latest = snapshot.expenses.last {
                search = ""
                category = ""
                currency = latest.money.currency
                anchor = latest.date
                selection = latest.id
            }
        }
        .sheet(item: $entry) { item in
            ExpenseEditor(entry: item, snapshot: snapshot, upgrade: snapshot.storageVersion < 4, message: message) { value in
                try save(value)
                entry = nil
            }
        }
    }

    private var periodPicker: some View {
        Picker("Period", selection: $period) {
            Text("Month").tag(ReportPeriod?.some(.month))
            Text("Quarter").tag(ReportPeriod?.some(.quarter))
            Text("Year").tag(ReportPeriod?.some(.year))
            Text("All").tag(ReportPeriod?.none)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
    }

    private func filters(codes: [String], code: String, items: [Expense]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let interval {
                    Button("Previous period", systemImage: "chevron.left") {
                        anchor = interval.start.addingTimeInterval(-1)
                    }.labelStyle(.iconOnly).buttonStyle(.studioIcon).help("Previous period")
                }
                Button(subtitle) { datePopover = true }
                    .buttonStyle(.studioLink)
                    .popover(isPresented: $datePopover) {
                        DatePicker("Date in period", selection: $anchor, displayedComponents: .date)
                            .datePickerStyle(.graphical).padding()
                            .onChange(of: anchor) {
                                if period == nil { period = .month }
                                datePopover = false
                            }
                    }
                if let interval {
                    Button("Next period", systemImage: "chevron.right") { anchor = interval.end }
                        .labelStyle(.iconOnly).buttonStyle(.studioIcon).help("Next period")
                }
                if codes.count > 1 {
                    Picker("Currency", selection: Binding(get: { code }, set: { currency = $0 })) {
                        ForEach(codes, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().fixedSize()
                } else if !code.isEmpty { Text("· " + code).font(.headline) }
                Spacer(minLength: 0)
                Button("Renewals") { schedules = true }
                    .buttonStyle(.studioLink)
                    .popover(isPresented: $schedules) {
                        Form { recurring }.studioForm().frame(width: 550, height: 445).studioSurface()
                    }
                if !items.isEmpty {
                    Button("By category") { breakdown = true }
                        .buttonStyle(.studioLink)
                        .popover(isPresented: $breakdown) {
                            Form { spending(items) }.studioForm().frame(width: 390, height: 320).studioSurface()
                        }
                }
            }
            HStack(spacing: 12) {
                TextField("Search expenses", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .help("Search notes, categories, currencies, dates or amounts")
                Picker("Category", selection: $category) {
                    Text("All categories").tag("")
                    Text("Uncategorized").tag("Uncategorized")
                    ForEach(ExpenseCategory.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                }.labelsHidden().fixedSize()
                if !category.isEmpty || !search.isEmpty { Button("Clear", action: reset).buttonStyle(.studioLink) }
            }
        }.padding(.horizontal, 8).padding(.trailing, 10).padding(.vertical, 6)
    }

    @ViewBuilder private var recurring: some View {
        let active = upcoming.filter { !softwareOnly || $0.0.category == .software }
        let stopped = snapshot.latestRecurringExpenses.filter {
            $0.schedule?.stopped == true && (!softwareOnly || $0.category == .software)
        }
        Section("Software · estimated annual cost") {
            if let totals = try? snapshot.annualSoftwareCommitments(in: calendar) {
                if totals.isEmpty { Text("No active software subscriptions.") }
                ForEach(totals.keys.sorted(), id: \.self) { code in
                    LabeledContent(code, value: totals[code, default: 0].displayAmount).monospacedDigit()
                }
            } else { Text("The annual cost could not be calculated exactly.") }
            Text("Based on the last recorded charge for each active software plan. Record each renewal only after you pay.").foregroundStyle(.secondary)
            Button("Record software subscription…") {
                var first = ExpenseEntry()
                first.category = .software
                first.cadence = .monthly
                schedules = false
                entry = first
            }.buttonStyle(.studioSecondary)
        }
        Section("Next renewals · all dates and currencies") {
            Picker("Show", selection: $softwareOnly) {
                Text("All recurring").tag(false)
                Text("Software").tag(true)
            }.pickerStyle(.segmented)
            if active.isEmpty { Text("No upcoming renewals.") }
            ForEach(active, id: \.0.id) { item, date in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.memo ?? item.categoryName)
                        Text("\(item.money.currency) \(item.money.amount.displayAmount) · \(item.schedule?.cadence.label ?? "")")
                            .foregroundStyle(.secondary)
                        Text(renewalLabel(date))
                    }
                    Spacer()
                    Button("Review next…") { schedules = false; entry = ExpenseEntry(previous: item, due: date) }.buttonStyle(.studioSecondary)
                    Button("Manage…") { schedules = false; correct(.expense(item)) }.buttonStyle(.studioSecondary)
                }
            }
            if !stopped.isEmpty {
                Text("Stopped").font(.headline)
                ForEach(stopped, id: \.id) { item in
                    HStack {
                        Text(item.memo ?? item.categoryName)
                        Spacer()
                        Button("Manage…") { schedules = false; correct(.expense(item)) }.buttonStyle(.studioSecondary)
                    }
                }
            }
            Text("Use Manage to change “Continue schedule” with a reason. This only updates SoloEdge reminders. Contact the provider to cancel a subscription.").foregroundStyle(.secondary)
        }
    }

    private func renewalLabel(_ date: Date) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: .now)
        if day == today { return "Due today" }
        return (day < today ? "Past due · " : "Due · ") + day.accountingDate(calendar)
    }

    @ViewBuilder private func spending(_ items: [Expense]) -> some View {
        Section("Spending by category") {
            if let totals = try? snapshot.categoryTotals(for: items) {
                ForEach(totals.keys.sorted(), id: \.self) { code in
                    let rows = totals[code] ?? [:]
                    ForEach(rows.keys.sorted(), id: \.self) { key in
                        LabeledContent(key, value: "\(code) \(rows[key, default: 0].displayAmount)").monospacedDigit()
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

struct ExpenseEditor: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State var entry: ExpenseEntry
    let snapshot: LedgerSnapshot
    let upgrade: Bool
    let message: (any Error) -> String
    let save: (ExpenseEntry) throws -> Void
    @State private var failure: String?
    @State private var discarding = false
    @State private var more = false
    @State private var scanning: ExpenseReceipt?
    @State private var duplicate: LedgerSnapshot.DuplicateExpense?
    @State private var confirmingDuplicate = false

    private func recordExpense() {
        do {
            var value = entry
            value.date = calendar.startOfDay(for: entry.date)
            try save(value)
        } catch { failure = message(error) }
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: entry.previous == nil ? "New expense" : "Review next occurrence",
                              subtitle: entry.date.accountingDate(calendar))
            Form {
                Section("Expense details") {
                    TextField("Expense amount", text: $entry.amount).monospacedDigit()
                    TextField("Expense currency code", text: $entry.currency)
                    TextField("Expense note (optional)", text: $entry.memo)
                    CategoryPicker(category: $entry.category)
                    if entry.category == nil, let suggested = snapshot.suggestedCategory(vendor: entry.vendor) ?? ReceiptSuggestions.category(for: entry.memo) {
                        Button("Use suggested category · " + suggested.rawValue) { entry.category = suggested }
                            .buttonStyle(.studioLink)
                    }
                    DatePicker("Expense date", selection: $entry.date, displayedComponents: .date)
                }
                Section {
                    DisclosureGroup("More details", isExpanded: $more) {
                        ExpenseAttribution(vendor: $entry.vendor, project: $entry.projectID, snapshot: snapshot)
                        if entry.currency.uppercased() == "INR" || !entry.includedGST.isEmpty {
                            TextField("GST included in total (optional INR)", text: $entry.includedGST).monospacedDigit()
                        }
                        if let previous = entry.previous {
                            Text("Review the actual charge and included GST. Changing its date leaves the original schedule in place. The previous receipt is not copied.")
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
                    if !more {
                        if !entry.vendor.isEmpty { LabeledContent("Vendor", value: entry.vendor) }
                        if let name = snapshot.projects.first(where: { $0.id == entry.projectID })?.name {
                            LabeledContent("Project", value: name)
                        }
                        if !entry.includedGST.isEmpty { LabeledContent("Included GST", value: entry.includedGST) }
                        if let cadence = entry.cadence { LabeledContent("Repeat", value: cadence.label) }
                    }
                }
                if snapshot.storageVersion < 8 && (entry.projectID != nil || !entry.vendor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    Text("Saving vendor or project details requires format 8. Keep a backup for older builds.")
                } else if !entry.includedGST.isEmpty {
                    Text(snapshot.storageVersion >= 5 ? "Included GST is recorded for review only." :
                         "Included GST is recorded for review only. Saving requires format 5. Keep a backup for older builds.")
                } else if upgrade && snapshot.storageVersion < 8 && (entry.category != nil || entry.receipt != nil || entry.cadence != nil) {
                    Text("Saving upgrades this ledger to format 4. Make a private backup first if you need an older build.")
                }
                Section("Attachment") {
                    ExpenseReceiptControl(file: $entry.receipt)
                    if let receipt = entry.receipt {
                        Button("Read receipt on this Mac…") { scanning = receipt }.buttonStyle(.studioSecondary)
                    }
                }
            }.studioForm()
            HStack {
                Button("Cancel") {
                    if !entry.vendor.isEmpty || entry.projectID != nil || !entry.amount.isEmpty || !entry.includedGST.isEmpty || !entry.memo.isEmpty || entry.receipt != nil || entry.category != nil || entry.cadence != nil { discarding = true }
                    else { dismiss() }
                }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                    .confirmationDialog("Discard this entry?", isPresented: $discarding) {
                        Button("Discard Entry", role: .destructive) { dismiss() }
                    }
                Spacer()
                Button("Record Expense") {
                    duplicate = snapshot.possibleDuplicateExpense(receipt: entry.receipt,
                        amount: try? Money(exactText: entry.amount, currency: entry.currency),
                        date: entry.date, calendar: calendar)
                    if duplicate == nil { recordExpense() } else { confirmingDuplicate = true }
                }
                .confirmationDialog("Record another expense?", isPresented: $confirmingDuplicate,
                                    titleVisibility: .visible) {
                    Button("Record Separate Expense", action: recordExpense)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(duplicate == .sameFile
                         ? "This attachment already exists in the ledger or its correction history."
                         : "An expense with this amount and currency already exists on this date.")
                }
                .buttonStyle(.studioPrimary)
                .keyboardShortcut(.defaultAction).disabled(entry.amount.isEmpty || entry.currency.isEmpty)
            }.studioFooter()
        }
        .studioSurface()
        .frame(minWidth: 510, idealWidth: 570, minHeight: 440, idealHeight: 630)
        .onAppear { if entry.previous != nil || !entry.includedGST.isEmpty || entry.cadence != nil { more = true } }
        .interactiveDismissDisabled()
        .sheet(item: $scanning) { receipt in ExpenseScanReview(receipt: receipt, entry: $entry) }
        .alert("Could not record expense", isPresented: Binding(get: { failure != nil },
               set: { if !$0 { failure = nil } })) { Button("OK") { failure = nil } } message: { Text(failure ?? "") }
    }
}

struct ExpenseAttribution: View {
    @Binding var vendor: String
    @Binding var project: UUID?
    let snapshot: LedgerSnapshot

    var body: some View {
        let names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        TextField("Vendor", text: $vendor)
        Picker("Client and project", selection: $project) {
            Text("Unassigned").tag(nil as UUID?)
            ForEach(snapshot.projects) { item in
                Text((names[item.companyID] ?? "Client") + " · " + item.name).tag(Optional(item.id))
            }
        }
    }
}
