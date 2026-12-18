import Foundation
import LedgerCore
import SwiftUI

private extension LedgerEntry {
    var recordName: String {
        switch self {
        case .invoice(let invoice): invoice.isDraft ? "Draft" : "Invoice"
        case .receipt: "Payment"
        case .expense: "Expense"
        case .payout: "Payout"
        case .retainer: "Retainer"
        }
    }

    var recordedAmount: Money {
        switch self {
        case .invoice(let invoice): invoice.total
        case .receipt(let receipt): receipt.gross
        case .expense(let expense): expense.money
        case .payout(let payout): payout.bankAmount
        case .retainer(let retainer): retainer.amountPerTerm
        }
    }

    var recordedDate: Date {
        switch self {
        case .invoice(let invoice): invoice.issued
        case .receipt(let receipt): receipt.receivedAt
        case .expense(let expense): expense.date
        case .payout(let payout): payout.depositedAt
        case .retainer(let retainer): retainer.startsAt
        }
    }

    func summary(in calendar: Calendar) -> String {
        let money = recordedAmount
        var parts = ["\(money.currency) \(money.decimalText)", recordedDate.accountingDate(calendar)]
        switch self {
        case .invoice(let invoice):
            parts.append(invoice.number ?? invoice.id.uuidString)
            parts.append("Due \(invoice.due.accountingDate(calendar))")
        case .receipt(let receipt):
            let ref = receipt.reference
            parts += [ref.source.platform, ref.source.account, ref.externalID]
            if let fee = receipt.fee { parts.append("Fee \(fee.decimalText)") }
            parts.append("Invoice \(receipt.invoiceID.uuidString)")
        case .expense(let expense):
            if let vendor = expense.vendor { parts.append(vendor) }
            if let project = expense.projectID { parts.append("Project " + project.uuidString) }
            if let memo = expense.memo { parts.append(memo) }
            parts.append(expense.categoryName)
            if let plan = expense.schedule { parts.append(plan.stopped ? "Repeats stopped" : plan.cadence.label) }
            if expense.receiptID != nil { parts.append("Receipt attached") }
            parts.append(expense.id.uuidString)
        case .payout(let payout):
            let ref = payout.reference
            parts += [ref.source.platform, ref.source.account, ref.externalID]
            parts.append("Receipts matched: \(payout.receiptReferences.count)")
        case .retainer(let retainer):
            parts.append("Months per term: \(retainer.monthsPerTerm)")
            if let end = retainer.endsAt { parts.append("Inactive from \(end.accountingDate(calendar))") }
            parts.append(retainer.id.uuidString)
        }
        return parts.joined(separator: " · ")
    }
}

struct CorrectionEditor: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss

    private struct Fields: Equatable {
        var reverse = false
        var amount: String
        var currency: String
        var date: Date
        var memo = ""
        var vendor = ""
        var expenseProject: UUID?
        var includedGST = ""
        var category: ExpenseCategory?
        var schedule: ExpenseSchedule?
        var file: ExpenseReceipt?
        var fee = ""
        var months = 1
        var hasEnd = false
        var end: Date
        var reason = ""

        init(_ original: LedgerEntry, snapshot: LedgerSnapshot) {
            amount = original.recordedAmount.decimalText
            currency = original.recordedAmount.currency
            date = original.recordedDate
            end = date
            switch original {
            case .invoice(let invoice): reverse = invoice.isDraft
            case .receipt(let receipt): fee = receipt.fee?.decimalText ?? ""
            case .expense(let expense):
                vendor = expense.vendor ?? ""
                expenseProject = expense.projectID
                memo = expense.memo ?? ""
                includedGST = expense.includedGST?.decimalText ?? ""
                category = expense.category
                schedule = expense.schedule
                file = snapshot.expenseReceipts.first { $0.id == expense.receiptID }
            case .retainer(let retainer):
                months = retainer.monthsPerTerm
                hasEnd = retainer.endsAt != nil
                end = retainer.endsAt ?? date
            case .payout: break
            }
        }
    }

    let original: LedgerEntry
    let snapshot: LedgerSnapshot
    let save: (LedgerEntry?, String, ExpenseReceipt?) throws -> Void
    let message: (any Error) -> String
    @State private var fields: Fields
    @State private var discarding = false
    @State private var confirming = false
    @State private var failure: String?
    @State private var proposed: LedgerEntry?

    init(original: LedgerEntry, snapshot: LedgerSnapshot, save: @escaping (LedgerEntry?, String, ExpenseReceipt?) throws -> Void,
         message: @escaping (any Error) -> String) {
        self.original = original
        self.snapshot = snapshot
        self.save = save
        self.message = message
        _fields = State(initialValue: Fields(original, snapshot: snapshot))
    }

    private var duplicateWarning: String {
        guard case .receipt(let candidate) = proposed,
              snapshot.receipts.contains(where: {
                  $0.invoiceID == candidate.invoiceID && $0.reference != candidate.reference &&
                  $0.gross == candidate.gross && calendar.isDate($0.receivedAt, inSameDayAs: candidate.receivedAt)
              }) else { return "" }
        return "Possible duplicate. Another payment on this invoice has the same date and amount. Confirm only if these are separate payments.\n\n"
    }

    private var action: String {
        if case .invoice(let invoice) = original {
            if invoice.isDraft { return "Discard Draft" }
            return fields.reverse ? "Void Invoice" : "Void and Create Draft"
        }
        return fields.reverse ? "Reverse \(original.recordName)" : "Correct \(original.recordName)"
    }

    private var impact: String {
        switch original {
        case .invoice(let invoice):
            if invoice.isDraft { return "This removes the draft from the project. Billed totals stay unchanged." }
            return "Voiding removes this invoice from billed totals and keeps its number reserved. Reverse attached payments first."
                + (fields.reverse ? "" : " Edit and issue the new draft separately.")
        case .receipt:
            return "This changes the invoice balance and collections. Reverse a linked payout before changing its payment."
        case .payout:
            return fields.reverse ? "The deposit will leave bank totals and its payments will return to payout matching."
                : "The corrected deposit changes bank totals. The matched payments stay the same."
        case .expense(let item):
            let totals = "Expense totals and net bank cash will update for the affected dates."
            if fields.reverse, let plan = item.schedule, snapshot.latestRecurringExpenses.contains(item) {
                return totals + (plan.index == 0 ? " This also ends the repeat schedule." :
                    " The previous active occurrence may return to the repeat schedule. Check Expenses after reversing.")
            }
            return totals
        case .retainer: return "Closing recurring revenue will update for the affected periods."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Correct " + original.recordName.lowercased(),
                              subtitle: "Review the original record before making changes.")
            Form {
                Section("Original \(original.recordName.lowercased())") {
                    Text(original.summary(in: calendar)).font(.headline).monospacedDigit().textSelection(.enabled)
                }
                Section("Correction") {
                    if case .invoice(let invoice) = original {
                        if !invoice.isDraft {
                            Picker("Action", selection: $fields.reverse) {
                                Text("Void and create replacement draft").tag(false)
                                Text("Void only").tag(true)
                            }
                        }
                    } else {
                        Picker("Action", selection: $fields.reverse) {
                            Text("Correct details").tag(false)
                            Text("Reverse entry").tag(true)
                        }
                        .pickerStyle(.segmented)
                        if !fields.reverse { editFields }
                    }
                    TextField("Reason for correction", text: $fields.reason, axis: .vertical).lineLimit(2...5)
                }
                Section("Before you confirm") {
                    if !fields.reverse && snapshot.storageVersion < 8 && (fields.expenseProject != nil || !fields.vendor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                        Text("Saving vendor or project details requires format 8. Keep a backup for older builds.")
                    } else if !fields.reverse && !fields.includedGST.isEmpty && snapshot.storageVersion < 5 {
                        Text("Saving included GST requires format 5. Keep a backup for older builds.")
                    } else if snapshot.storageVersion < 4 && !fields.reverse && (fields.category != nil || fields.file != nil) {
                        Text("This upgrades the ledger to format 4. Save a private backup first if you need an older build.")
                    } else if snapshot.storageVersion < 3 {
                        Text("This saves in format 3. Older builds cannot open it. Save a private backup first if you may need to roll back.")
                    }
                    Text(impact)
                    Text("The local history keeps the original, reason and any replacement. No money moves and no refund or message is sent.")
                        .foregroundStyle(.secondary)
                }
            }
            .studioForm()
            HStack {
                Spacer()
                Button("Cancel") {
                    if fields != Fields(original, snapshot: snapshot) { discarding = true } else { dismiss() }
                }.buttonStyle(.studioSecondary)
                .keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard correction changes?", isPresented: $discarding) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                }
                Button("Review Correction…") {
                    do {
                        proposed = try replacement()
                        if proposed == original { throw BillingError.unchanged }
                        confirming = true
                    } catch { failure = message(error) }
                }
                .buttonStyle(.studioPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(fields.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .confirmationDialog("\(action)?", isPresented: $confirming) {
                    Button(action, role: .destructive) {
                        do {
                            let attachment = fields.file.flatMap { file in
                                fields.reverse || snapshot.expenseReceipts.contains(where: { $0.id == file.id }) ? nil : file
                            }
                            try save(proposed, fields.reason.trimmingCharacters(in: .whitespacesAndNewlines), attachment)
                        }
                        catch { failure = message(error) }
                    }
                } message: {
                    Text(duplicateWarning + (proposed.map { "Replacement · " + $0.summary(in: calendar) + "\n\n" } ?? "") + impact)
                }
            }.studioFooter()
        }
        .studioSurface()
        .frame(minWidth: 540, idealWidth: 590, minHeight: 440, idealHeight: 630)
        .interactiveDismissDisabled()
        .alert("Could not save correction", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    @ViewBuilder private var editFields: some View {
        if case .receipt(let receipt) = original {
            TextField("Gross amount (\(receipt.gross.currency))", text: $fields.amount)
            if receipt.reference.source.kind == .intermediary {
                TextField("Platform fee (blank for none)", text: $fields.fee)
            }
        } else {
            TextField("Amount", text: $fields.amount)
            TextField("Currency code", text: $fields.currency)
        }
        DatePicker(dateLabel, selection: $fields.date, displayedComponents: .date)
        switch original {
        case .expense(let expense):
            ExpenseAttribution(vendor: $fields.vendor, project: $fields.expenseProject, snapshot: snapshot)
            CategoryPicker(category: $fields.category)
            if fields.currency.uppercased() == "INR" || !fields.includedGST.isEmpty {
                TextField("GST included in total (optional INR)", text: $fields.includedGST)
            }
            if fields.schedule != nil && snapshot.latestRecurringExpenses.contains(expense) {
                Toggle("Continue schedule", isOn: Binding(get: { fields.schedule?.stopped == false },
                                                           set: { fields.schedule?.stopped = !$0 }))
                Text("Repeat dates stay anchored to the first occurrence.")
                    .foregroundStyle(.secondary)
            }
            ExpenseReceiptControl(file: $fields.file)
            TextField("Expense note", text: $fields.memo, axis: .vertical).lineLimit(1...4)
        case .retainer(let retainer):
            Picker("Months per term", selection: $fields.months) {
                ForEach(Set([1, 3, 12, retainer.monthsPerTerm]).sorted(), id: \.self) { Text(String($0)) }
            }
            Toggle("Set an end date", isOn: $fields.hasEnd)
            if fields.hasEnd {
                DatePicker("First inactive date", selection: $fields.end, displayedComponents: .date)
            }
        default: EmptyView()
        }
    }

    private var dateLabel: String {
        switch original {
        case .receipt: "Received date"
        case .payout: "Deposit date"
        case .expense: "Expense date"
        case .retainer: "Starts on"
        case .invoice: "Invoice date"
        }
    }

    private func replacement() throws -> LedgerEntry? {
        guard !fields.reverse else { return nil }
        let date = fields.date == original.recordedDate ? fields.date : calendar.startOfDay(for: fields.date)
        let money = try Money(exactText: fields.amount, currency: fields.currency)
        switch original {
        case .invoice(let old):
            return .invoice(try Invoice(id: UUID(), companyID: old.companyID, projectID: old.projectID,
                                        total: old.total, issued: old.issued, due: old.due, isDraft: true,
                                        lines: old.lines, details: old.details, billingCycle: old.billingCycle))
        case .receipt(let old):
            let fee = fields.fee.trimmingCharacters(in: .whitespacesAndNewlines)
            return .receipt(try ClientReceipt(reference: old.reference, invoiceID: old.invoiceID, gross: money,
                                              fee: fee.isEmpty ? nil : Money(exactText: fee, currency: fields.currency),
                                              receivedAt: date))
        case .payout(let old):
            return .payout(BankPayout(reference: old.reference, receiptReferences: old.receiptReferences,
                                      bankAmount: money, depositedAt: date))
        case .expense(let old):
            let memo = fields.memo.trimmingCharacters(in: .whitespacesAndNewlines)
            return .expense(try Expense(id: old.id, money: money, date: date, memo: memo.isEmpty ? nil : memo,
                                    category: fields.category, schedule: fields.schedule, receiptID: fields.file?.id,
                                    includedGST: fields.includedGST.isEmpty ? nil : Money(exactText: fields.includedGST, currency: "INR"),
                                    vendor: fields.vendor, projectID: fields.expenseProject))
        case .retainer(let old):
            let end = fields.end == old.endsAt ? fields.end : calendar.startOfDay(for: fields.end)
            return .retainer(try Retainer(id: old.id, amountPerTerm: money, monthsPerTerm: fields.months,
                                          startsAt: date, endsAt: fields.hasEnd ? end : nil, projectID: old.projectID))
        }
    }
}

struct CorrectionHistory: View {
    @Environment(\.calendar) private var calendar
    let corrections: [Correction]
    let attachments: [ExpenseReceipt]

    var body: some View {
        Section("Correction history") {
            if corrections.isEmpty {
                Text("No corrections recorded.").foregroundStyle(.secondary)
            }
            ForEach(corrections.reversed(), id: \.id) { change in
                DisclosureGroup {
                    Text("Original · " + change.original.summary(in: calendar))
                    if case .expense(let old) = change.original,
                       let file = attachments.first(where: { $0.id == old.receiptID }) {
                        Text(file.name)
                        SaveReceiptButton(file: file)
                    }
                    if let replacement = change.replacement {
                        Text("Replacement · " + replacement.summary(in: calendar))
                    }
                    Text("Reason · " + change.reason)
                } label: {
                    HStack {
                        Text(title(change)).fontWeight(.semibold)
                        Spacer()
                        Text(change.date.accountingDate(calendar)).monospacedDigit().foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
        }
    }

    private func title(_ change: Correction) -> String {
        if case .invoice(let invoice) = change.original {
            if invoice.isDraft { return "Draft discarded" }
            return change.replacement == nil ? "Invoice voided" : "Invoice voided and draft created"
        }
        return change.original.recordName + (change.replacement == nil ? " reversed" : " corrected")
    }
}
