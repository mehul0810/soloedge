import AppKit
import Foundation
import LedgerCore
import SwiftUI

enum WorkspacePage: String, Hashable, CaseIterable, Sendable {
    case overview = "Overview", clients = "Clients", projects = "Projects", invoices = "Invoices"
    case retainers = "Retainers", expenses = "Expenses"
    case reports = "Reports", corrections = "Activity History", transfers = "Import & Backup"

    var symbol: String {
        switch self {
        case .overview: "house"
        case .clients: "person.2"
        case .projects: "square.3.layers.3d"
        case .invoices: "doc.text"
        case .expenses: "creditcard"
        case .retainers: "repeat"
        case .corrections: "clock.arrow.circlepath"
        case .reports: "chart.bar"
        case .transfers: "externaldrive"
        }
    }
}

struct AccountingSettings: View {
    @Binding var zone: TimeZone
    let demo: Bool
    @State private var proposed: String?
    @State private var confirming = false

    var body: some View {
        Section("Accounting calendar") {
            LabeledContent("Current time zone", value: zone.identifier)
            Picker("Accounting time zone", selection: Binding(get: { proposed ?? zone.identifier },
                                                              set: { proposed = $0 })) {
                ForEach(AccountingCalendar.timeZoneChoices(including: zone), id: \.self) { identifier in
                    Text(verbatim: identifier).tag(identifier)
                }
            }
            .onChange(of: zone.identifier) { proposed = nil }
            Text(demo ? "Changes apply only to this demo session." :
                    "Saved on this Mac. When restoring a backup elsewhere, select this same zone before importing payments.")
                .foregroundStyle(.secondary)
            Button("Change Time Zone…") { confirming = true }.buttonStyle(.studioSecondary)
                .disabled(proposed == nil || proposed == zone.identifier)
                .confirmationDialog("Use \(proposed ?? zone.identifier) for accounting?", isPresented: $confirming) {
                    Button("Change Time Zone") {
                        guard let proposed, let newZone = TimeZone(identifier: proposed) else { return }
                        if !demo { AccountingCalendar.select(newZone, in: .soloEdgeAccounting) }
                        zone = newZone
                    }
                } message: {
                    Text("Saved timestamps stay unchanged. Dates may move between reporting periods and previously imported CSV dates may conflict.")
                }
        }
    }
}

struct ReceiptHistory: View {
    let correct: (LedgerEntry) -> Void
    @Environment(\.calendar) private var calendar
    let snapshot: LedgerSnapshot
    let selection: TransactionReference?
    @State private var query = ""
    @State private var source: PaymentSource.Kind?

    var body: some View {
        let invoices = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0) })
        let companies = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        let payouts = Dictionary(uniqueKeysWithValues: snapshot.payouts.flatMap { payout in
            payout.receiptReferences.map { ($0, payout.reference.externalID) }
        })
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let records = snapshot.receipts.filter { receipt in
            if let selection { return receipt.reference == selection }
            guard source == nil || receipt.reference.source.kind == source else { return false }
            guard !term.isEmpty else { return true }
            let invoice = invoices[receipt.invoiceID]
            let ref = receipt.reference
            return [invoice.flatMap { companies[$0.companyID] } ?? "", invoice?.number ?? "",
                    receipt.invoiceID.uuidString, ref.externalID, ref.source.account, ref.source.platform,
                    receipt.gross.currency, receipt.gross.decimalText, receipt.gross.amount.displayAmount,
                    payouts[ref] ?? ""].contains { $0.localizedCaseInsensitiveContains(term) }
        }.sorted { $0.receivedAt > $1.receivedAt }
        if selection == nil && !snapshot.receipts.isEmpty {
            Section {
                HStack(spacing: 12) {
                    TransactionSearch(prompt: "Find a client, invoice, reference or amount", query: $query)
                    Picker("Source", selection: $source) {
                        Text("All").tag(nil as PaymentSource.Kind?)
                        Text("Bank").tag(Optional(PaymentSource.Kind.directBank))
                        Text("Platform").tag(Optional(PaymentSource.Kind.intermediary))
                    }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.large)
                }
            }
        }
        if records.isEmpty {
            Section("Payment history") {
                Text(snapshot.receipts.isEmpty ? "Record your first payment from an issued invoice." : "No matching payments.")
                    .foregroundStyle(.secondary)
                if !snapshot.receipts.isEmpty && selection == nil {
                    Button("Clear Filters") { query = ""; source = nil }.buttonStyle(.studioLink)
                }
            }
        } else {
            TransactionHistory(title: "Payment history", records: records, id: \.reference, match: selection) { receipt in
                let invoice = invoices[receipt.invoiceID]
                let client = invoice.flatMap { companies[$0.companyID] } ?? "Unlinked client"
                let label = invoice?.number ?? String(receipt.invoiceID.uuidString.prefix(8))
                let status = receipt.reference.source.kind == .directBank ? "Bank deposit" :
                    payouts[receipt.reference] != nil ? "Matched" : receipt.net == 0 ? "Fully withheld" : "Awaiting payout"
                return TransactionSummary(date: receipt.receivedAt, title: client, subtitle: label + " · " + receipt.reference.source.platform,
                                          money: receipt.gross, status: status)
            } detail: { receipt in
                LabeledContent("Account", value: receipt.reference.source.account).textSelection(.enabled)
                LabeledContent("Reference", value: receipt.reference.externalID).textSelection(.enabled)
                LabeledContent("Invoice ID", value: receipt.invoiceID.uuidString).textSelection(.enabled)
                if let fee = receipt.fee {
                    LabeledContent("Fee", value: fee.currency + " " + fee.amount.displayAmount).monospacedDigit()
                    LabeledContent("Net", value: fee.currency + " " + receipt.net.displayAmount).monospacedDigit().fontWeight(.semibold)
                }
                if let payout = payouts[receipt.reference] {
                    Text("Reverse payout \(payout) in Activity History before changing this payment.").textSelection(.enabled)
                } else {
                    Button("Correct or Reverse Payment…") { correct(.receipt(receipt)) }.buttonStyle(.studioLink)
                }
            }
        }
    }
}

struct RecordSearch: View {
    struct Result: Sendable {
        let page: WorkspacePage
        let title: String
        var company: UUID?
        var project: UUID?
        var invoice: UUID?
        var receipt: TransactionReference?
        var payout: TransactionReference?
        var expense: UUID?
        var keywords = ""
        var context = ""
    }

    @Environment(\.dismiss) private var dismiss
    @State private var selected = 0
    @State private var index: [Result] = []
    @State private var matches: [Result] = []
    @State private var query = ""
    let snapshot: LedgerSnapshot
    let select: (Result) -> Void

    @State private var loading = true
    @State private var scope: WorkspacePage?
    private struct Search: Equatable {
        let query: String
        let scope: WorkspacePage?
        let loading: Bool
    }

    nonisolated private static func results(_ snapshot: LedgerSnapshot) -> [Result] {
        let clients = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        let projects = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0) })
        let invoices = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, $0) })
        var rows = snapshot.companies.map { client in
            let info = client.details
            let terms = [info?.email, info?.contactName, info?.phone, info?.gstin, info?.country]
            return Result(page: .clients, title: client.name, company: client.id,
                          keywords: terms.compactMap { $0 }.joined(separator: " "), context: info?.contactName ?? "")
        }
        for p in snapshot.projects {
            rows.append(Result(page: .projects, title: "\(clients[p.companyID] ?? "") · \(p.name)",
                               company: p.companyID, project: p.id, keywords: p.details?.reference ?? ""))
        }
        for i in snapshot.invoices.reversed() {
            guard let project = projects[i.projectID]?.name else { continue }
            let title = "\(i.number ?? (i.isDraft ? "Draft" : "Invoice")) · \(i.total.currency) \(i.total.decimalText)"
            let context = "\(clients[i.companyID] ?? "Client") · \(project) · \(i.id.uuidString.prefix(8))"
            let keywords = [i.id.uuidString, i.isDraft ? "draft" : "issued", i.details?.billTo ?? ""]
                + i.lines.map(\.description)
            rows.append(Result(page: .invoices, title: title, company: i.companyID, project: i.projectID,
                               invoice: i.id, keywords: keywords.joined(separator: " "), context: context))
        }
        for r in snapshot.receipts {
            let invoice = invoices[r.invoiceID]
            let context = [invoice.flatMap { clients[$0.companyID] }, invoice.flatMap { projects[$0.projectID]?.name },
                           invoice?.number ?? String(r.invoiceID.uuidString.prefix(8))]
                .compactMap { $0 }.joined(separator: " · ")
            let keywords = [r.reference.source.account, r.invoiceID.uuidString, invoice?.details?.billTo ?? ""]
            rows.append(Result(page: .corrections, title: "Payment · \(r.reference.source.platform) · \(r.reference.externalID) · \(r.gross.currency) \(r.gross.decimalText)",
                               receipt: r.reference, keywords: "Payments " + keywords.joined(separator: " "), context: context))
        }
        for e in snapshot.expenses {
            rows.append(Result(page: .expenses, title: "\(e.memo ?? e.categoryName) · \(e.money.currency) \(e.money.decimalText)", expense: e.id, keywords: e.categoryName, context: e.vendor ?? ""))
        }
        for p in snapshot.payouts {
            rows.append(Result(page: .corrections, title: "Payout · \(p.reference.source.platform) · \(p.reference.externalID) · \(p.bankAmount.currency) \(p.bankAmount.decimalText)", payout: p.reference, keywords: "Payouts"))
        }
        for r in snapshot.retainers {
            guard let id = r.projectID, let project = projects[id] else { continue }
            rows.append(Result(page: .retainers, title: "\(project.name) · \(r.amountPerTerm.currency) \(r.amountPerTerm.decimalText)",
                               company: project.companyID, project: id, context: clients[project.companyID] ?? ""))
        }
        for i in rows.indices {
            let row = rows[i]
            rows[i].keywords = [row.page.rawValue, row.title, row.context, row.keywords].joined(separator: " ")
        }
        return rows
    }

    private func filter(_ text: String) {
        query = text
        selected = 0
        matches = []
    }

    private func search(_ request: Search) async {
        guard !request.loading else { return }
        let term = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty { try? await Task.sleep(for: .milliseconds(110)) }
        guard !Task.isCancelled else { return }
        let work = Task.detached(priority: .userInitiated) { [index] in
            index.filter { row in
                !Task.isCancelled && (request.scope == nil || row.page == request.scope)
                    && (term.isEmpty || row.keywords.localizedCaseInsensitiveContains(term))
            }
        }
        let rows = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        matches = rows
        selected = 0
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Search records", subtitle: "Clients, projects, invoices and transactions")
            HStack(spacing: 12) {
                SearchField(change: filter, move: { offset in
                    selected = max(0, min(matches.count - 1, selected + offset))
                }, open: {
                    if matches.indices.contains(selected) { select(matches[selected]) }
                })
                Button("Close") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Picker("Search in", selection: $scope) {
                Text("All records").tag(nil as WorkspacePage?)
                ForEach([WorkspacePage.clients, .projects, .invoices, .expenses, .retainers, .corrections], id: \.self) {
                    Text($0.rawValue).tag(Optional($0))
                }
            }.onChange(of: scope) { filter(query) }.padding(.horizontal, 20).padding(.bottom, 10)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(matches.indices, id: \.self) { position in
                            resultRow(matches[position], highlighted: position == selected)
                                .id(position)
                        }
                    }.padding(8)
                }
                .onChange(of: selected) { proxy.scrollTo(selected) }
                .onChange(of: query) { if !matches.isEmpty { proxy.scrollTo(0, anchor: .top) } }
                .overlay {
                    if loading { ProgressView("Preparing search…") } else if index.isEmpty {
                        ContentUnavailableView("No records yet", systemImage: "tray",
                                               description: Text("Add a client or record an expense to get started."))
                    } else if matches.isEmpty {
                        ContentUnavailableView("No matching records", systemImage: "magnifyingglass",
                                               description: Text("Try a client, invoice number, payment reference or amount."))
                    }
                }
            }
            .background(InvoiceStudio.paper)
            HStack {
                Text(matches.count == 1 ? "1 result" : "\(matches.count) results")
                Spacer()
                Text("↑ ↓ Select     ↩ Open     Esc Close")
            }.font(.callout).foregroundStyle(.secondary).studioFooter()
        }
        .frame(width: 640, height: 490).studioSurface()
        .task(id: snapshot.revision) {
            loading = true
            matches = []
            let rows = await Task.detached(priority: .userInitiated) { [snapshot] in Self.results(snapshot) }.value
            guard !Task.isCancelled else { return }
            index = rows
            loading = false
        }
        .task(id: Search(query: query, scope: scope, loading: loading)) {
            await search(Search(query: query, scope: scope, loading: loading))
        }
    }

    private func resultRow(_ row: Result, highlighted: Bool) -> some View {
        Button { select(row) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if !row.context.isEmpty {
                        Text(row.context).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Text(row.page.rawValue).font(.callout).foregroundStyle(.secondary)
                Image(systemName: "return").opacity(highlighted ? 1 : 0).accessibilityHidden(true)
            }
            .padding(10)
            .background(Color.accentColor.opacity(highlighted ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.studioRow)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    // Keep the insertion point in the field while routing navigation commands to the results.
    private struct SearchField: NSViewRepresentable {
        let change: (String) -> Void
        let move: (Int) -> Void
        let open: () -> Void

        func makeCoordinator() -> Coordinator { Coordinator(self) }

        func makeNSView(context: Context) -> NSSearchField {
            let field = NSSearchField()
            field.controlSize = .large
            field.font = .systemFont(ofSize: 15)
            field.delegate = context.coordinator
            field.placeholderString = "Search clients, invoice numbers, references or amounts"
            field.setAccessibilityLabel("Search all records")
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
            return field
        }

        func updateNSView(_ field: NSSearchField, context: Context) {
            context.coordinator.actions = self
        }

        @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
            var actions: SearchField
            init(_ actions: SearchField) { self.actions = actions }

            func controlTextDidChange(_ notification: Notification) {
                guard let field = notification.object as? NSSearchField else { return }
                actions.change(field.stringValue)
            }

            func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
                guard !textView.hasMarkedText() else { return false }
                switch command {
                case #selector(NSResponder.moveDown(_:)): actions.move(1)
                case #selector(NSResponder.moveUp(_:)): actions.move(-1)
                case #selector(NSResponder.insertNewline(_:)): actions.open()
                default: return false
                }
                return true
            }
        }
    }
}
