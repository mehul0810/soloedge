import Foundation
import LedgerCore
import SwiftUI

struct RetainerSection: View {
    let correct: (LedgerEntry) -> Void
    @Environment(\.calendar) private var accounting
    let apply: (RetainerChange) throws -> Void
    let upgrade: Bool
    let retainers: [Retainer]
    let save: (String, String, Int, Date, Date?) -> Bool

    private struct Action: Identifiable {
        let id = UUID()
        let retainer: Retainer
        let renewing: Bool
    }
    @State private var action: Action?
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
                let calendar = accounting
                if save(amount, currency, months, calendar.startOfDay(for: startsAt),
                        hasEnd ? calendar.startOfDay(for: endsAt) : nil) {
                    amount = ""
                }
            }
            .disabled(amount.isEmpty || currency.isEmpty)
        }

        Section("Terms and renewals") {
            if retainers.isEmpty {
                Text("No retainers for this project.").foregroundStyle(.secondary)
            } else {
                Text("Term dates are reminders only. Use Renew to change the rate going forward. Corrections change historical reports.")
                    .foregroundStyle(.secondary)
            }
            let today = accounting.startOfDay(for: .now)
            let starts = Set(retainers.map(\.startsAt))
            let dates = Dictionary(uniqueKeysWithValues: retainers.map { ($0.id, reviewDate($0, today)) })
            ForEach(retainers.sorted { dates[$0.id, default: .distantFuture] < dates[$1.id, default: .distantFuture] }, id: \.id) { item in
                let state = item.status(at: .now)
                let next = item.nextTermDate(onOrAfter: today, calendar: accounting)
                let continued = item.endsAt.map { starts.contains($0) } ?? false
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(item.amountPerTerm.currency) \(item.amountPerTerm.decimalText) every \(item.monthsPerTerm) mo.")
                            .font(.headline).monospacedDigit()
                        Spacer()
                        Text(state.rawValue).foregroundStyle(.secondary)
                    }
                    Text("Starts \(item.startsAt.accountingDate(accounting))")
                    if let next {
                        Text("Next term · \(next.accountingDate(accounting))")
                    }
                    if let end = item.endsAt {
                        Text("First inactive date · \(end.accountingDate(accounting))")
                        if continued {
                            Text("Another project term starts on this date.").foregroundStyle(.secondary)
                        } else if state != .ended {
                            Label("Renewal due \(end.accountingDate(accounting))", systemImage: "calendar")
                        }
                    }
                    HStack {
                        if !continued {
                            Button("Renew…") { action = Action(retainer: item, renewing: true) }
                        }
                        if state != .ended {
                            Button("End Retainer…") { action = Action(retainer: item, renewing: false) }
                        }
                        Button("Correct or Reverse Retainer…") { correct(.retainer(item)) }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .sheet(item: $action) { request in
            RetainerChangeSheet(item: request.retainer, renewing: request.renewing,
                                calendar: accounting, upgrade: upgrade, apply: apply)
        }
    }

    private func reviewDate(_ item: Retainer, _ today: Date) -> Date {
        guard item.status(at: .now) != .ended else { return .distantFuture }
        return item.nextTermDate(onOrAfter: today, calendar: accounting) ?? item.endsAt ?? .distantFuture
    }
}

private struct RetainerChangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: Retainer
    let renewing: Bool
    let calendar: Calendar
    let upgrade: Bool
    let apply: (RetainerChange) throws -> Void
    @State private var amount: String
    @State private var currency: String
    @State private var months: Int
    @State private var effective: Date
    @State private var end: Date
    @State private var hasEnd = false
    @State private var confirming = false
    @State private var failure: String?

    init(item: Retainer, renewing: Bool, calendar: Calendar, upgrade: Bool,
         apply: @escaping (RetainerChange) throws -> Void) {
        self.item = item
        self.renewing = renewing
        self.calendar = calendar
        self.upgrade = upgrade
        self.apply = apply
        let today = calendar.startOfDay(for: .now)
        let first = calendar.date(byAdding: .day, value: 1, to: item.startsAt) ?? item.startsAt
        let date = renewing ? item.endsAt ?? item.nextTermDate(onOrAfter: today, calendar: calendar) ?? max(first, today)
                            : max(today, first)
        _effective = State(initialValue: date)
        _end = State(initialValue: calendar.date(byAdding: .month, value: min(item.monthsPerTerm, 1200), to: date) ?? date)
        _amount = State(initialValue: item.amountPerTerm.decimalText)
        _currency = State(initialValue: item.amountPerTerm.currency)
        _months = State(initialValue: item.monthsPerTerm)
    }

    private var boundary: Date {
        if renewing, let end = item.endsAt { return end }
        return calendar.startOfDay(for: effective)
    }

    private var impact: String {
        let date = boundary.accountingDate(calendar)
        if renewing {
            return "The current rate stops on \(date). The new rate starts that day. Earlier periods keep their previous rate."
        }
        return "This term stops contributing to recurring revenue on \(date). Other terms and invoices stay unchanged."
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(renewing ? "Renew retainer" : "End retainer") {
                    LabeledContent("Current rate", value: "\(item.amountPerTerm.currency) \(item.amountPerTerm.decimalText) every \(item.monthsPerTerm) mo.")
                    if renewing, item.endsAt != nil {
                        LabeledContent("New term starts", value: boundary.accountingDate(calendar))
                    } else {
                        DatePicker(renewing ? "New term starts" : "First inactive date",
                                   selection: $effective, displayedComponents: .date)
                    }
                    if renewing {
                        TextField("Amount per term", text: $amount)
                        TextField("Currency code", text: $currency)
                        Picker("Months per term", selection: $months) {
                            ForEach(Set([1, 3, 12, item.monthsPerTerm]).sorted(), id: \.self) { Text(String($0)) }
                        }
                        Toggle("Set an end date", isOn: $hasEnd)
                        if hasEnd {
                            DatePicker("First inactive date", selection: $end, displayedComponents: .date)
                        }
                    }
                }
                Section {
                    Text(impact)
                    if boundary < calendar.startOfDay(for: .now) {
                        Text("This date is in the past. Historical reports will change.").bold()
                    }
                    if upgrade && (!renewing || item.endsAt == nil) {
                        Text("This saves history in format 3. Save a private backup first if you need to use an older build.")
                    }
                    Text("No invoice, payment or automatic renewal is created.").foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(renewing ? "Renew Retainer…" : "End Retainer…") { confirming = true }
                    .keyboardShortcut(.defaultAction)
                    .confirmationDialog(impact, isPresented: $confirming) {
                        Button(renewing ? "Renew Retainer" : "End Retainer") { submit() }
                    }
            }.padding()
        }
        .frame(width: 520, height: 530)
        .interactiveDismissDisabled()
        .alert("Could not save the retainer", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { failure = nil } } message: { Text(failure ?? "") }
    }

    private func submit() {
        do {
            if renewing {
                try apply(.renew(item, effective: boundary, amount: Money(exactText: amount, currency: currency),
                                 months: months, firstInactive: hasEnd ? calendar.startOfDay(for: end) : nil))
            } else {
                try apply(.end(item, firstInactive: boundary))
            }
            dismiss()
        } catch {
            failure = switch error {
            case RetainerChangeError.invalidBoundary: "Choose a date after the term starts. An early end must precede any existing end date."
            case RetainerChangeError.overlappingTerm: "Another term starts that day or overlaps this project and currency. Review the existing dates."
            case LedgerError.invalidMoney: "Enter a positive decimal amount without grouping separators."
            case LedgerError.invalidCurrency: "Enter a valid currency code."
            case LedgerStorageError.staleWorkspace: "Another session changed the ledger. Reopen SoloEdge."
            case LedgerStorageError.writerBusy: "Another session is saving. Try again shortly."
            default: "Check the ledger and try again. No changes were saved."
            }
        }
    }
}
