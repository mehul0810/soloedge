import Foundation
import LedgerCore
import SwiftUI

enum DraftAmount {
    case total(amount: String, currency: String)
    case itemized([InvoiceLine])
}

struct InvoiceDraftSection: View {
    @Environment(\.calendar) private var accounting
    @Environment(\.dismiss) private var dismiss
    @State private var discarding = false
    @State private var form: Fields
    @State private var initial: Fields
    private let editing: Bool
    private let copying: Bool
    private let save: (DraftAmount, Date, Date, InvoiceDetails) throws -> Void
    private let showError: (any Error) -> Void

    private struct DraftLine: Identifiable, Equatable {
        var id = UUID()
        var detail = ""
        var amount = ""

        func invoiceLine(currency: String) throws -> InvoiceLine {
            try InvoiceLine(id: id, description: detail, amount: Money(exactText: amount, currency: currency))
        }
    }

    private struct Fields: Equatable {
        var itemized = false
        var amount = ""
        var currency = "INR"
        var issued = Date.now
        var due: Date?
        var netDays = 30
        var lines = [DraftLine()]
        var seller = ""
        var billTo = ""
        var terms = ""
        var note = ""

        init(original: Invoice?, editing: Bool) {
            guard let original else { return }
            currency = original.total.currency
            issued = original.issued
            due = original.due
            seller = original.details?.seller ?? ""
            billTo = original.details?.billTo ?? ""
            terms = original.details?.terms ?? ""
            note = original.details?.note ?? ""
            itemized = !original.lines.isEmpty
            if itemized {
                lines = original.lines.map {
                    DraftLine(id: editing ? $0.id : UUID(), detail: $0.description, amount: $0.amount.decimalText)
                }
            } else {
                amount = original.total.decimalText
            }
        }

        func makeLines() throws -> [InvoiceLine] {
            try lines.map { try $0.invoiceLine(currency: currency) }
        }

        var details: InvoiceDetails {
            InvoiceDetails(seller: seller, billTo: billTo, terms: terms, note: note)
        }
    }

    init(original: Invoice?, editing: Bool,
         save: @escaping (DraftAmount, Date, Date, InvoiceDetails) throws -> Void,
         showError: @escaping (any Error) -> Void) {
        let fields = Fields(original: original, editing: editing)
        _form = State(initialValue: fields)
        _initial = State(initialValue: fields)
        self.editing = editing
        self.copying = original != nil && !editing
        self.save = save
        self.showError = showError
    }

    private var dueDate: Date {
        form.due ?? accounting.date(byAdding: .day, value: form.netDays, to: form.issued) ?? form.issued
    }

    private var missingAmount: Bool {
        form.itemized ? form.lines.contains { $0.detail.isEmpty || $0.amount.isEmpty } : form.amount.isEmpty
    }

    var body: some View {
        Section(editing ? "Edit draft" : copying ? "New draft from invoice" : "New invoice draft") {
            if copying {
                Text("Check the copied dates and terms. The new draft has no payments or invoice number.")
                    .foregroundStyle(.secondary)
            }
            TextField("Currency code", text: $form.currency)
            Toggle("Use line items", isOn: $form.itemized)
            if form.itemized {
                lineEditor
            } else {
                TextField("Amount (e.g. 1250.50)", text: $form.amount)
                if initial.itemized {
                    Text("Saving a single total removes the line items from this draft.")
                        .foregroundStyle(.secondary)
                }
            }
            TextField("Work description or note", text: $form.note, axis: .vertical).lineLimit(1...5)
        }
        Section("Payment schedule") {
            DatePicker("Invoice date", selection: $form.issued, displayedComponents: .date)
            Picker("Due after", selection: Binding(
                get: { form.due == nil ? form.netDays : -1 },
                set: { days in
                    if days == -1 {
                        form.due = dueDate
                    } else {
                        form.netDays = days
                        form.due = nil
                    }
                }
            )) {
                Text("Same day").tag(0)
                ForEach([7, 15, 30, 45, 60], id: \.self) { days in Text("Net \(days)").tag(days) }
                Text("Custom date").tag(-1)
            }
            DatePicker("Due date", selection: Binding(get: { dueDate }, set: { form.due = $0 }),
                       displayedComponents: .date)
            TextField("Payment terms and instructions", text: $form.terms, axis: .vertical).lineLimit(1...5)
        }
        Section("Billing details") {
            TextField("Seller name and address", text: $form.seller, axis: .vertical).lineLimit(2...6)
            TextField("Client billing details (optional)", text: $form.billTo, axis: .vertical).lineLimit(2...6)
            if !form.details.isComplete {
                Text("You can save a draft now. Add seller details and payment terms before issuing a final invoice.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        HStack {
            Spacer()
            Button("Cancel") {
                if form != initial { discarding = true } else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
            .confirmationDialog("Discard unsaved changes?", isPresented: $discarding) {
                Button("Discard Changes", role: .destructive) { dismiss() }
            }
            Button(editing ? "Save Changes" : "Save Draft", action: saveDraft)
                .keyboardShortcut(.defaultAction)
                .disabled(form.currency.isEmpty || missingAmount || (editing && form == initial))
        }
    }

    @ViewBuilder
    private var lineEditor: some View {
        ForEach(Array(form.lines.enumerated()), id: \.element.id) { index, line in
            if let binding = bindingForLine(line.id) {
                TextField("Line \(index + 1) description", text: binding.detail, axis: .vertical).lineLimit(1...4)
                HStack {
                    TextField("Line \(index + 1) amount", text: binding.amount)
                    if form.lines.count > 1 {
                        Button("Remove line \(index + 1)", systemImage: "minus.circle") {
                            form.lines.removeAll { $0.id == line.id }
                        }
                        .labelStyle(.iconOnly).help("Remove line \(index + 1)")
                    }
                }
            }
        }
        Button("Add Line", systemImage: "plus") { form.lines.append(DraftLine()) }
        if let total = try? InvoiceLine.total(for: form.makeLines()) {
            LabeledContent("Invoice total", value: "\(total.currency) \(total.decimalText)")
                .monospacedDigit()
        }
    }

    private func bindingForLine(_ id: UUID) -> Binding<DraftLine>? {
        guard let line = form.lines.first(where: { $0.id == id }) else { return nil }
        return Binding {
            form.lines.first(where: { $0.id == id }) ?? line
        } set: { updated in
            if let index = form.lines.firstIndex(where: { $0.id == id }) {
                form.lines[index] = updated
            }
        }
    }

    private func saveDraft() {
        do {
            let entry: DraftAmount = form.itemized ? .itemized(try form.makeLines())
                : .total(amount: form.amount, currency: form.currency)
            // Editing text alone must not move historical dates to a different local midnight.
            let issue = editing && form.issued == initial.issued ? initial.issued : accounting.startOfDay(for: form.issued)
            let due = editing && dueDate == initial.due ? dueDate : accounting.startOfDay(for: dueDate)
            try save(entry, issue, due, form.details)
        } catch {
            showError(error)
        }
    }
}
