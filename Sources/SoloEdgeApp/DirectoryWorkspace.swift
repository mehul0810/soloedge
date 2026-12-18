import LedgerCore
import SwiftUI

struct DirectoryWorkspace: View {
    let snapshot: LedgerSnapshot
    let isClient: Bool
    @Binding var company: UUID?
    @Binding var project: UUID?
    let save: (DirectoryDraft) throws -> Void
    let showProjects: () -> Void
    let showInvoices: () -> Void
    let create: () -> Void
    let showRetainers: () -> Void
    let open: (Invoice) -> Void
    @Environment(\.calendar) private var calendar
    @State private var showArchived = false
    @State private var query = ""
    @State private var editor: DirectoryDraft?

    private struct Request: Equatable {
        let revision: UUID
        let clients: Bool
    }
    @State private var loaded: (Request, DirectorySummary?)?

    private var entries: [(UUID, String)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ fields: [String?]) -> Bool {
            term.isEmpty || fields.contains { $0?.localizedCaseInsensitiveContains(term) == true }
        }
        if isClient {
            return snapshot.companies.compactMap { item in
                let details = item.details
                guard (showArchived || details?.archived != true), matches([item.name, details?.contactName, details?.email, details?.phone, details?.gstin, details?.country]) else { return nil }
                return (item.id, item.name)
            }
        }
        return snapshot.projects.compactMap { item in
            guard item.companyID == company,
                  matches([item.name, item.details?.scope, item.details?.reference]) else { return nil }
            return (item.id, item.name)
        }
    }

    var body: some View {
        let request = Request(revision: snapshot.revision, clients: isClient)
        let archived = Set(snapshot.companies.filter { $0.details?.archived == true }.map(\.id))
        let matches = entries
        let selected = matches.first { $0.0 == (isClient ? company : project) }
        let summary = loaded?.0 == request ? loaded?.1 : nil
        VStack(spacing: 0) {
            StudioHeader(title: isClient ? "Clients" : "Projects",
                         subtitle: isClient ? "Companies and their projects" : "Invoices and recurring work") {
                if !isClient {
                    Picker("Client", selection: $company) {
                        Text("Choose a client").tag(nil as UUID?)
                        ForEach(snapshot.companies) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 280).controlSize(.large)
                    .onChange(of: company) { query = "" }
                }
                Button(isClient ? "New client" : "New project") { editor = DirectoryDraft(parent: isClient ? nil : company) }
                    .buttonStyle(.studioPrimary).disabled(!isClient && company == nil)
            }
            HSplitView {
                VStack(spacing: 0) {
                    TextField(isClient ? "Find a client" : "Find a project", text: $query)
                        .textFieldStyle(.roundedBorder).controlSize(.large).padding(14)
                    if isClient && !archived.isEmpty {
                        Toggle("Include archived", isOn: $showArchived)
                            .padding(.bottom, 10)
                    }
                    Divider()
                    List(selection: isClient ? $company : $project) {
                        ForEach(matches, id: \.0) { id, title in
                            let count = summary?.invoices[id]?.count ?? 0
                            VStack(alignment: .leading, spacing: 4) {
                                if isClient && archived.contains(id) { Text("Archived").font(.caption).foregroundStyle(.secondary) }
                                Text(title).font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1).help(title)
                                Text(summary == nil ? "—" : count == 1 ? "1 invoice" : "\(count) invoices")
                                    .font(.callout).foregroundStyle(.secondary)
                            }.padding(.vertical, 8).tag(id)
                            .contextMenu {
                                Button(isClient ? "View Projects" : "View Invoices") {
                                    if isClient { company = id; showProjects() }
                                    else { project = id; showInvoices() }
                                }
                            }
                        }
                    }.listStyle(.inset).scrollContentBackground(.hidden)
                    .overlay {
                        if matches.isEmpty {
                            Text(query.isEmpty ? "No records yet" : "No matches").foregroundStyle(.secondary)
                        }
                    }
                }.frame(minWidth: 215, idealWidth: 340, maxWidth: 480)
                Group {
                    if let selected {
                        if let summary {
                            inspector(id: selected.0, title: selected.1, summary: summary)
                        } else if loaded?.0 == request {
                            Text("Couldn’t calculate exact totals. Check the invoice amounts.")
                        } else {
                            ProgressView("Loading details…")
                        }
                    } else {
                        VStack(spacing: 12) {
                            if !isClient && snapshot.companies.isEmpty {
                                Text("Add a client before creating a project.").foregroundStyle(.secondary)
                                Button("Add a Client", action: showProjects).buttonStyle(.studioPrimary)
                            } else {
                                Text(isClient ? "Select a client" : "Select a project").font(.title2.bold())
                                if !query.isEmpty { Button("Clear Search") { query = "" }.buttonStyle(.studioLink) }
                                else if !isClient && company == nil { Text("Choose a client above.").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }.frame(minWidth: 290, maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
            .padding(.trailing, 10).padding(.bottom, 10)
        }
        .onChange(of: company, initial: true) {
            if isClient, let company, archived.contains(company) {
                showArchived = true
                if !matches.contains(where: { $0.0 == company }) { query = "" }
            }
        }
        .task(id: request) {
            let work = Task.detached(priority: .userInitiated) { [snapshot] in
                try DirectorySummary(snapshot: snapshot, clients: request.clients)
            }
            let summary = try? await work.value
            if !Task.isCancelled { loaded = (request, summary) }
        }
        .sheet(item: $editor) { draft in
            DirectoryEditor(draft: draft, snapshot: snapshot) { value in
                try save(value)
                if value.archived { showArchived = true }
                query = ""
            }
        }
    }

    private func inspector(id: UUID, title: String, summary: DirectorySummary) -> some View {
        let invoices = summary.invoices[id] ?? []
        let totals = summary.totals[id] ?? [:]
        let linked = snapshot.projects.filter { $0.companyID == id }
        let draft = DirectoryDraft(existing: id, parent: isClient ? nil : company, name: title,
                                   client: isClient ? snapshot.companies.first { $0.id == id }?.details : nil,
                                   project: isClient ? nil : snapshot.projects.first { $0.id == id }?.details)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(isClient ? "Client" : snapshot.companies.first { $0.id == company }?.name ?? "Project")
                        .foregroundStyle(.secondary)
                    Text(title).font(.system(size: 26, weight: .bold)).textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(totals.keys.sorted(), id: \.self) { currency in
                    if let amounts = totals[currency] {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("All time · " + currency).font(.headline)
                            LabeledContent("Billed", value: amounts.billed.displayAmount)
                            LabeledContent("Collected", value: amounts.collected.displayAmount)
                            LabeledContent("Outstanding", value: amounts.outstanding.displayAmount).fontWeight(.semibold)
                            if amounts.expenses > 0 {
                                LabeledContent("Project expenses", value: amounts.expenses.displayAmount)
                                LabeledContent("Billed less expenses", value: amounts.billedLessExpenses.displayAmount)
                            }
                        }.monospacedDigit()
                    }
                }
                Button("Edit details…") { editor = draft }.buttonStyle(.studioLink)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { actions }.fixedSize()
                    VStack(alignment: .leading, spacing: 10) { actions }
                }
                ForEach(draft.fields(in: calendar), id: \.0) { field in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(field.0).foregroundStyle(.secondary)
                        Text(verbatim: field.1).textSelection(.enabled)
                    }
                }
                if isClient {
                    Divider()
                    Text("Projects").font(.title2.bold())
                    if linked.isEmpty { Text("Add a project to start invoicing.").foregroundStyle(.secondary) }
                    ForEach(linked) { item in
                        Button {
                            project = item.id
                            showInvoices()
                        } label: {
                            HStack {
                                Text(item.name)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.studioLink).help("View invoices for " + item.name)
                    }
                }
                Divider()
                Text("Recent invoices").font(.title2.bold())
                if invoices.isEmpty { Text("No invoices yet.").foregroundStyle(.secondary) }
                ForEach(invoices.prefix(12), id: \.id) { invoice in
                    Button { open(invoice) } label: {
                        HStack {
                            Text(invoice.number ?? (invoice.isDraft ? "Draft" : "Invoice"))
                                .fontWeight(.medium)
                            Spacer()
                            Text(invoice.total.currency + " " + invoice.adjustedAmount(before: nil).displayAmount)
                                .fontWeight(.semibold).monospacedDigit()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.studioRow)
                    Divider()
                }
            }.font(.system(size: 14)).padding(22).frame(maxWidth: .infinity, alignment: .leading)
        }.id(id)
    }

    @ViewBuilder private var actions: some View {
        if isClient {
            Button("View Projects", action: showProjects).buttonStyle(.studioSecondary)
        } else {
            Button("View Invoices", action: showInvoices).buttonStyle(.studioSecondary)
            Button("Retainers", action: showRetainers).buttonStyle(.studioSecondary)
        }
        Button("New Invoice…", action: create).buttonStyle(.studioPrimary)
    }
}
