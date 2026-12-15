import Foundation
import LedgerCore
import SwiftUI

enum WorkspacePage: String, Hashable {
    case overview = "Overview", clients = "Clients", projects = "Projects", invoices = "Invoices"
    case payments = "Payments", payouts = "Platform Payouts", expenses = "Expenses", retainers = "Retainers"
    case corrections = "Corrections", reports = "Reports", transfers = "Import & Backup", settings = "Settings"

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .clients: "person.2"
        case .projects: "folder"
        case .invoices: "doc.text"
        case .payments: "creditcard"
        case .payouts: "building.columns"
        case .expenses: "cart"
        case .retainers: "repeat"
        case .corrections: "clock.arrow.circlepath"
        case .reports: "chart.bar"
        case .transfers: "externaldrive"
        case .settings: "gearshape"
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
                ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0) }
            }
            Text(demo ? "Changes apply only to this demo session." :
                    "Saved on this Mac. When restoring a backup elsewhere, select this same zone before importing payments.")
                .foregroundStyle(.secondary)
            Button("Change Time Zone…") { confirming = true }
                .disabled(proposed == nil || proposed == zone.identifier)
                .confirmationDialog("Use \(proposed ?? zone.identifier) for accounting?", isPresented: $confirming) {
                    Button("Change Time Zone") {
                        guard let proposed, let newZone = TimeZone(identifier: proposed) else { return }
                        if !demo { AccountingCalendar.select(newZone, in: .standard) }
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

    var body: some View {
        Section("Payment history") {
            if snapshot.receipts.isEmpty { Text("No payments recorded yet.").foregroundStyle(.secondary) }
            ForEach(snapshot.receipts.filter { selection == nil || $0.reference == selection }.sorted { $0.receivedAt > $1.receivedAt }, id: \.reference) { receipt in
                DisclosureGroup {
                    LabeledContent("Account", value: receipt.reference.source.account)
                    LabeledContent("Reference", value: receipt.reference.externalID)
                    LabeledContent("Invoice ID", value: receipt.invoiceID.uuidString)
                    if let payout = snapshot.payouts.first(where: { $0.receiptReferences.contains(receipt.reference) }) {
                        Text("Reverse payout \(payout.reference.externalID) in Platform Payouts before changing this payment.")
                    } else {
                        Button("Correct or Reverse Payment…") { correct(.receipt(receipt)) }
                    }
                    if let fee = receipt.fee { LabeledContent("Fee", value: fee.decimalText) }
                } label: {
                    LabeledContent {
                        Text("\(receipt.gross.currency) \(receipt.gross.decimalText)").monospacedDigit()
                    } label: {
                        Text(receipt.reference.source.platform)
                        Text(receipt.receivedAt.accountingDate(calendar))
                    }
                }.textSelection(.enabled)
            }
        }
    }
}

struct RecordSearch: View {
    struct Result {
        let page: WorkspacePage
        let title: String
        var company: UUID?
        var project: UUID?
        var invoice: UUID?
        var transaction: TransactionReference?
        var expense: UUID?
        var keywords = ""
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var active: Bool
    @State private var query = ""
    let snapshot: LedgerSnapshot
    let select: (Result) -> Void

    private var results: [Result] {
        let clients = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        let projects = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0.name) })
        var rows = snapshot.companies.map { Result(page: .clients, title: $0.name, company: $0.id) }
        for p in snapshot.projects {
            rows.append(Result(page: .projects, title: "\(clients[p.companyID] ?? "") · \(p.name)",
                               company: p.companyID, project: p.id))
        }
        for i in snapshot.invoices.reversed() {
            guard let project = projects[i.projectID] else { continue }
            let title = "\(i.number ?? (i.isDraft ? "Draft" : "Invoice")) · \(project) · \(i.total.currency) \(i.total.decimalText) · \(i.id.uuidString.prefix(8))"
            rows.append(Result(page: .invoices, title: title, company: i.companyID, project: i.projectID,
                               invoice: i.id, keywords: [clients[i.companyID] ?? "", i.id.uuidString,
                               i.isDraft ? "draft" : "issued"].joined(separator: " ") + " " +
                                i.lines.map(\.description).joined(separator: " ")))
        }
        for r in snapshot.receipts {
            rows.append(Result(page: .payments, title: "\(r.reference.source.platform) · \(r.reference.externalID) · \(r.gross.currency) \(r.gross.decimalText)",
                               transaction: r.reference, keywords: r.reference.source.account + " " + r.invoiceID.uuidString))
        }
        for e in snapshot.expenses {
            rows.append(Result(page: .expenses, title: "\(e.memo ?? e.categoryName) · \(e.money.currency) \(e.money.decimalText)", expense: e.id, keywords: e.categoryName))
        }
        for p in snapshot.payouts {
            rows.append(Result(page: .payouts, title: "\(p.reference.source.platform) · \(p.reference.externalID) · \(p.bankAmount.currency) \(p.bankAmount.decimalText)", transaction: p.reference))
        }
        for r in snapshot.retainers {
            guard let id = r.projectID, let project = snapshot.projects.first(where: { $0.id == id }) else { continue }
            rows.append(Result(page: .retainers, title: "\(project.name) · \(r.amountPerTerm.currency) \(r.amountPerTerm.decimalText)",
                               company: project.companyID, project: id))
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { term.isEmpty || "\($0.page.rawValue) \($0.title) \($0.keywords)".localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        let matches = results
        VStack {
            HStack {
                TextField("Search clients, projects, references or amounts", text: $query)
                    .textFieldStyle(.roundedBorder).focused($active)
                    .onSubmit { if let first = matches.first { select(first) } }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.top, .horizontal])
            List(matches.indices, id: \.self) { index in
                let row = matches[index]
                Button { select(row) } label: {
                    HStack {
                        Label(row.title, systemImage: row.page.symbol).lineLimit(2)
                        Spacer()
                        Text(row.page.rawValue).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        }
        .frame(width: 600, height: 400)
        .onAppear { active = true }
    }
}
