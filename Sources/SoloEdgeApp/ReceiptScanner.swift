import SwiftUI
import LedgerCore

struct ExpenseScanReview: View {
    let receipt: ExpenseReceipt
    @Binding var entry: ExpenseEntry
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: ReceiptSuggestions?
    @State private var failed = false
    @State private var merchant = false
    @State private var date = false
    @State private var amount = false
    @State private var gst = false
    @State private var category = false

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Review receipt", subtitle: receipt.name)
            Form {
                if let values = suggestions {
                    Section("Choose which fields to replace") {
                        if let text = values.merchant { Toggle("Expense note · " + text, isOn: $merchant) }
                        if let day = values.date { Toggle("Date · " + day.accountingDate(calendar), isOn: $date) }
                        if let total = values.amount {
                            Toggle("Amount · " + (values.currency ?? entry.currency) + " " + total, isOn: $amount)
                            if values.currency == nil {
                                Text("Currency unclear. Check the expense currency before recording.").foregroundStyle(.secondary)
                            }
                        }
                        if let tax = values.includedGST {
                            Toggle("Included GST · INR " + tax, isOn: $gst).disabled(!amount)
                        }
                        if amount && !gst && !entry.includedGST.isEmpty {
                            Text("The existing GST amount will remain. Check it before recording.")
                        }
                        if let value = values.category { Toggle("Category · " + value.rawValue, isOn: $category) }
                        if values.merchant == nil && values.date == nil && values.amount == nil && values.category == nil {
                            Text("No fields recognized. Enter the details manually.")
                        }
                    }
                    Text("Check each value against the receipt. Numeric dates use day/month/year or year/month/day. Only the first PDF page is read. You can edit the draft before recording.")
                } else if failed {
                    Text("Could not read this attachment. Enter the details manually or try a clearer image.")
                } else {
                    ProgressView("Reading on this Mac…")
                }
            }.studioForm()
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply selected") {
                    guard let values = suggestions, entry.receipt?.id == receipt.id else { return }
                    if merchant, let value = values.merchant { entry.memo = value }
                    if date, let value = values.date { entry.date = value }
                    if amount, let value = values.amount {
                        entry.amount = value
                        if let code = values.currency { entry.currency = code }
                        if gst, let tax = values.includedGST { entry.includedGST = tax }
                    }
                    if category { entry.category = values.category }
                    dismiss()
                }.buttonStyle(.studioPrimary).disabled(!(merchant || date || amount || category))
            }.studioFooter()
        }.studioSurface().frame(width: 510, height: 430)
        .task {
            let file = receipt
            let zoneCalendar = calendar
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try ReceiptScanner.read(file, calendar: zoneCalendar)
                }.value
                if !Task.isCancelled { suggestions = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
