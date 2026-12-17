import AppKit
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct FollowUpSheet: View {
    let snapshot: LedgerSnapshot
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var items = [PaymentFollowUp]()
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Payment follow-ups", subtitle: "Overdue numbered invoices · latest balances")
            if failed {
                ContentUnavailableView("Check payment amounts", systemImage: "exclamationmark.triangle",
                                       description: Text("A balance could not be calculated exactly."))
            } else if items.isEmpty {
                ContentUnavailableView("No overdue invoices", systemImage: "checkmark.circle",
                                       description: Text("Open numbered invoices appear here after their due date."))
            } else {
                Form {
                    ForEach(items) { item in
                        DisclosureGroup {
                            FollowUpEditor(item: item, message: item.message(calendar: calendar))
                        } label: {
                            VStack(alignment: .leading) {
                                Text("\(item.number) · \(item.client)").font(.headline)
                                Text("Due \(item.due, style: .date) · \(item.balance.currency) \(item.balance.decimalText)")
                                    .foregroundStyle(.secondary).monospacedDigit().environment(\.timeZone, item.timeZone)
                            }
                        }
                    }
                }.studioForm()
            }
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.studioPrimary).keyboardShortcut(.cancelAction) }.studioFooter()
        }.frame(width: 610, height: 510).studioSurface()
        .task {
            do { items = try snapshot.followUps(at: .now, calendar: calendar) }
            catch { failed = true }
        }
    }
}

private struct FollowUpEditor: View {
    let item: PaymentFollowUp
    @State var message: String
    @Environment(\.calendar) private var calendar
    @State private var date = Date.now
    @State private var status = ""

    var body: some View {
        TextEditor(text: $message).frame(height: 130)
            .accessibilityLabel("Editable payment follow-up")
        HStack {
            Button("Copy message") {
                let board = NSPasteboard.general
                board.clearContents()
                status = board.setString(message, forType: .string) ? "Message copied." : "Couldn’t copy the message."
            }.buttonStyle(.studioSecondary)
            Spacer()
            DatePicker("Follow up", selection: $date, displayedComponents: .date)
            Button("Save .ics…") {
                let panel = NSSavePanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "ics") ?? .data]
                panel.nameFieldStringValue = "Follow-up.ics"
                panel.message = "Includes the invoice number. Import the file in Calendar to add the event."
                guard panel.runModal() == .OK, let destination = panel.url else { return }
                do {
                    try item.calendarFile(on: date, calendar: calendar).write(to: destination, options: .withoutOverwriting)
                    status = "Calendar file saved."
                } catch { status = "Choose a new filename in a writable folder." }
            }.buttonStyle(.studioSecondary)
        }
        Text(status.isEmpty ? "Review before copying. SoloEdge doesn’t send email." : status)
            .font(.callout).foregroundStyle(.secondary)
    }
}
