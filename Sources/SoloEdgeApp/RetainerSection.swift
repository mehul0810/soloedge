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
    @State private var creating = false
    @State private var status: Retainer.Status?
    @State private var amount = ""
    @State private var currency = "INR"
    @State private var months = 1
    @State private var startsAt = Date.now
    @State private var hasEnd = false
    @State private var endsAt = Date.now

    var body: some View {
        if !retainers.isEmpty {
            Section {
                HStack {
                    Picker("Terms", selection: $status) {
                        Text("All").tag(nil as Retainer.Status?)
                        Text("Active").tag(Optional(Retainer.Status.active))
                        Text("Scheduled").tag(Optional(Retainer.Status.scheduled))
                        Text("Ended").tag(Optional(Retainer.Status.ended))
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                    Spacer()
                    Button(creating ? "Hide Form" : "New Retainer") { creating.toggle() }.buttonStyle(.studioLink)
                }
            }
        }
        if retainers.isEmpty || creating {
            Section("New retainer") {
                Text("Retainers track recurring run rate only. They do not create invoices or collect payments.")
                    .foregroundStyle(.secondary)
                TextField("Amount per term", text: $amount).monospacedDigit()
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
                        hasEnd = false
                        creating = false
                        status = nil
                    }
                }
                .buttonStyle(.studioPrimary)
                .disabled(amount.isEmpty || currency.isEmpty || (hasEnd && calendarDayInvalid))
                if hasEnd && calendarDayInvalid {
                    Text("Choose a first inactive date after the start date.").foregroundStyle(.secondary)
                }
            }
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
            let visible = retainers.filter { status == nil || status == $0.status(at: .now) }
            if visible.isEmpty && status != nil && !retainers.isEmpty {
                Button("No matching terms. Show All") { status = nil }.buttonStyle(.studioLink)
            }
            ForEach(visible.sorted { dates[$0.id, default: .distantFuture] < dates[$1.id, default: .distantFuture] }, id: \.id) { item in
                let state = item.status(at: .now)
                let next = item.nextTermDate(onOrAfter: today, calendar: accounting)
                let continued = item.endsAt.map { starts.contains($0) } ?? false
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(state.rawValue).font(.callout.weight(.semibold))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background((state == .active ? Color.green : state == .scheduled ? Color.blue : Color.gray)
                                .opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        Text(cadence(item.monthsPerTerm)).foregroundStyle(.secondary)
                        Spacer()
                        Text(item.amountPerTerm.currency + " " + item.amountPerTerm.amount.displayAmount)
                            .font(.title3.bold()).monospacedDigit()
                    }
                    LabeledContent("Starts", value: item.startsAt.accountingDate(accounting))
                    if let next {
                        LabeledContent("Next term", value: next.accountingDate(accounting))
                    }
                    if let end = item.endsAt {
                        LabeledContent("First inactive date", value: end.accountingDate(accounting))
                        if continued {
                            Text("Another project term starts on this date.").foregroundStyle(.secondary)
                        } else if state != .ended {
                            Text("Renewal due \(end.accountingDate(accounting))").fontWeight(.medium)
                        }
                    }
                    HStack {
                        if !continued {
                            Button("Renew…") { action = Action(retainer: item, renewing: true) }
                        }
                        if state != .ended {
                            Button("End Retainer…") { action = Action(retainer: item, renewing: false) }
                        }
                        Spacer()
                        Button("Correct or Reverse Retainer…") { correct(.retainer(item)) }
                    }.buttonStyle(.studioLink)
                }
                .padding(.vertical, 6)
            }
        }
        .sheet(item: $action) { request in
            RetainerChangeSheet(item: request.retainer, renewing: request.renewing,
                                calendar: accounting, upgrade: upgrade, apply: apply)
        }
    }

    private var calendarDayInvalid: Bool {
        accounting.startOfDay(for: startsAt) >= accounting.startOfDay(for: endsAt)
    }

    private func cadence(_ months: Int) -> String {
        switch months {
        case 1: "Monthly"
        case 3: "Quarterly"
        case 12: "Annually"
        default: "Every \(months) months"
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
            StudioSheetHeader(title: renewing ? "Renew retainer" : "End retainer",
                              subtitle: "Started " + item.startsAt.accountingDate(calendar))
            Form {
                Section("Retainer terms") {
                    LabeledContent("Current rate", value: "\(item.amountPerTerm.currency) \(item.amountPerTerm.amount.displayAmount) every \(item.monthsPerTerm) mo.")
                    if renewing, item.endsAt != nil {
                        LabeledContent("New term starts", value: boundary.accountingDate(calendar))
                    } else {
                        DatePicker(renewing ? "New term starts" : "First inactive date",
                                   selection: $effective, displayedComponents: .date)
                    }
                    if renewing {
                        TextField("Amount per term", text: $amount).monospacedDigit()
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
                Section("Before you confirm") {
                    Text(impact)
                    if boundary < calendar.startOfDay(for: .now) {
                        Text("This date is in the past. Historical reports will change.").bold()
                    }
                    if upgrade && (!renewing || item.endsAt == nil) {
                        Text("This saves history in format 3. Save a private backup first if you need to use an older build.")
                    }
                    Text("No invoice, payment or automatic renewal is created.").foregroundStyle(.secondary)
                }
            }.studioForm()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                Button(renewing ? "Renew Retainer…" : "End Retainer…") { confirming = true }
                    .buttonStyle(.studioPrimary)
                    .keyboardShortcut(.defaultAction)
                    .confirmationDialog(impact, isPresented: $confirming) {
                        Button(renewing ? "Renew Retainer" : "End Retainer") { submit() }
                    }
            }.studioFooter()
        }
        .studioSurface()
        .frame(minWidth: 490, idealWidth: 550, minHeight: 420, idealHeight: 590)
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
