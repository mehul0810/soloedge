import LedgerCore
import SwiftUI

struct DirectoryWorkspace: View {
    let snapshot: LedgerSnapshot
    let isClient: Bool
    @Binding var company: UUID?
    @Binding var project: UUID?
    @Binding var name: String
    let add: () -> Void
    let showProjects: () -> Void
    let showInvoices: () -> Void
    let create: () -> Void
    let showRetainers: () -> Void
    let open: (Invoice) -> Void
    @State private var query = ""
    @FocusState private var naming: Bool

    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (isClient || company != nil)
    }

    private func submit() {
        guard canAdd else { return }
        query = ""
        add()
    }

    var body: some View {
        let entries = isClient ? snapshot.companies.map { ($0.id, $0.name) } :
            snapshot.projects.filter { $0.companyID == company }.map { ($0.id, $0.name) }
        let matches = entries.filter { query.isEmpty || $0.1.localizedCaseInsensitiveContains(query) }
        let selected = matches.first { $0.0 == (isClient ? company : project) }
        let grouped = Dictionary(grouping: snapshot.invoices) { isClient ? $0.companyID : $0.projectID }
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
                Button(isClient ? "New client" : "New project") { naming = true }
                    .buttonStyle(.studioPrimary).disabled(!isClient && company == nil)
            }
            HSplitView {
                VStack(spacing: 0) {
                    TextField(isClient ? "Find a client" : "Find a project", text: $query)
                        .textFieldStyle(.roundedBorder).controlSize(.large).padding(14)
                    Divider()
                    List(selection: isClient ? $company : $project) {
                        ForEach(matches, id: \.0) { id, title in
                            let count = grouped[id]?.count ?? 0
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1).help(title)
                                Text(count == 1 ? "1 invoice" : "\(count) invoices")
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
                    HStack {
                        TextField(isClient ? "New client name" : "New project name", text: $name)
                            .focused($naming).onSubmit(submit)
                            .textFieldStyle(.roundedBorder)
                        Button("Add", action: submit).buttonStyle(.studioPrimary).disabled(!canAdd)
                            .accessibilityLabel(isClient ? "Add client" : "Add project")
                    }.controlSize(.large).studioFooter().disabled(!isClient && company == nil)
                }.frame(minWidth: 215, idealWidth: 340, maxWidth: 480)
                Group {
                    if let selected {
                        inspector(id: selected.0, title: selected.1, invoices: grouped[selected.0] ?? [])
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
    }

    private func inspector(id: UUID, title: String, invoices: [Invoice]) -> some View {
        let linked = snapshot.projects.filter { $0.companyID == id }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(isClient ? "Client" : snapshot.companies.first { $0.id == company }?.name ?? "Project")
                        .foregroundStyle(.secondary)
                    Text(title).font(.system(size: 26, weight: .bold)).textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { actions }.fixedSize()
                    VStack(alignment: .leading, spacing: 10) { actions }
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
                ForEach(invoices.sorted { $0.issued > $1.issued }.prefix(12), id: \.id) { invoice in
                    Button { open(invoice) } label: {
                        HStack {
                            Text(invoice.number ?? (invoice.isDraft ? "Draft" : "Invoice"))
                                .fontWeight(.medium)
                            Spacer()
                            Text(invoice.total.currency + " " + invoice.total.amount.displayAmount)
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
