import Foundation
import LedgerCore
import SwiftUI

enum DraftAmount {
    case total(amount: String, currency: String)
    case itemized([InvoiceLine])
}

struct InvoiceDraftSection: View {
    let save: (DraftAmount, Date, Date) throws -> Void
    let showError: (any Error) -> Void

    private struct DraftLine: Identifiable {
        let id = UUID()
        var detail = ""
        var amount = ""

        func invoiceLine(currency: String) throws -> InvoiceLine {
            try InvoiceLine(id: id, description: detail, amount: Money(exactText: amount, currency: currency))
        }
    }

    @State private var itemized = false
    @State private var amount = ""
    @State private var currency = "INR"
    @State private var issued = Date.now
    @State private var due = Calendar.current.date(byAdding: .day, value: 30, to: .now) ?? .now
    @State private var lines = [DraftLine()]

    var body: some View {
        Section("New invoice draft") {
            TextField("Currency code", text: $currency)
            Toggle("Use line items", isOn: $itemized)
            if itemized {
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    if let binding = bindingForLine(line.id) {
                        TextField("Line \(index + 1) description", text: binding.detail)
                        TextField("Line \(index + 1) amount", text: binding.amount)
                        if lines.count > 1 {
                            Button("Remove unsaved line \(index + 1)") {
                                lines.removeAll { $0.id == line.id }
                            }
                        }
                    }
                }
                Button("Add Line") { lines.append(DraftLine()) }
                if let total = try? InvoiceLine.total(for: makeLines()) {
                    LabeledContent("Invoice total", value: "\(total.currency) \(total.decimalText)")
                        .monospacedDigit()
                }
            } else {
                TextField("Amount (e.g. 1250.50)", text: $amount)
            }
            DatePicker("Invoice date", selection: $issued, displayedComponents: .date)
            DatePicker("Due date", selection: $due, displayedComponents: .date)
            Button("Save Draft", action: saveDraft)
                .disabled(currency.isEmpty || (itemized ? lines.contains { $0.detail.isEmpty || $0.amount.isEmpty }
                                                         : amount.isEmpty))
        }
    }

    private func bindingForLine(_ id: UUID) -> Binding<DraftLine>? {
        guard let line = lines.first(where: { $0.id == id }) else { return nil }
        return Binding {
            lines.first(where: { $0.id == id }) ?? line
        } set: { updated in
            if let index = lines.firstIndex(where: { $0.id == id }) {
                lines[index] = updated
            }
        }
    }

    private func makeLines() throws -> [InvoiceLine] {
        try lines.map { try $0.invoiceLine(currency: currency) }
    }

    private func saveDraft() {
        let calendar = Calendar.current
        do {
            let entry: DraftAmount = itemized ? .itemized(try makeLines()) : .total(amount: amount, currency: currency)
            try save(entry, calendar.startOfDay(for: issued), calendar.startOfDay(for: due))
            amount = ""
            lines = [DraftLine()]
        } catch {
            showError(error)
        }
    }
}
