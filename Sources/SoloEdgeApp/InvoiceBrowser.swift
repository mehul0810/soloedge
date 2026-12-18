import LedgerCore
import SwiftUI

struct InvoiceFilter {
    enum Status: String, CaseIterable {
        case all = "All", draft = "Draft", open = "Open", overdue = "Overdue", paid = "Paid"

        var title: String { self == .paid ? "Settled" : rawValue }
    }

    struct Cutoff {
        let due: Date
        let end: Date
        let currency: String
    }

    var period: ReportPeriod?
    var anchor = Date.now
    var query = ""
    var status = Status.all
    var cutoff: Cutoff?
    var project: UUID?
}

struct InvoiceBrowser<Detail: View>: View {
    @Environment(\.calendar) private var calendar
    let snapshot: LedgerSnapshot
    let fiscalMonth: Int
    @Binding var filter: InvoiceFilter
    let focused: UUID?
    let open: (Invoice) -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var scheme
    let recurring: () -> Void
    let followUps: () -> Void
    let create: () -> Void
    @ViewBuilder let detail: () -> Detail
    @State private var selected = Set<UUID>()
    @State private var previewID: UUID?
    @FocusState private var searching: Bool
    @AppStorage("invoice.status") private var lastStatus = InvoiceFilter.Status.all
    @AppStorage("invoices.columns") private var columns = TableColumnCustomization<Row>()
    @AppStorage("invoices.sort") private var savedSort = "date"
    @AppStorage("invoices.ascending") private var ascending = false
    @State private var initialized = false
    @State private var order = [KeyPathComparator(\Row.issued, order: .reverse)]

    private struct Row: Identifiable {
        let invoice: Invoice
        let client: String
        let project: String
        let balance: Decimal
        let status: InvoiceFilter.Status
        let linked: Bool
        var id: UUID { invoice.id }
        var issued: Date { invoice.issued }
        var due: Date { invoice.due }
        var label: String { invoice.number ?? String(id.uuidString.prefix(8)) }
        var amount: String { invoice.total.currency + " " + invoice.total.amount.displayAmount }
        var state: String { status.title }
    }

    private var sortKeys: [String: KeyPathComparator<Row>] {
        ["date": .init(\.issued), "due": .init(\.due), "number": .init(\.label),
         "client": .init(\.client), "status": .init(\.state)]
    }

    private var rows: [Row] {
        let clients = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        let projects = Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, $0.name) })
        let interval = periodInterval
        let today = calendar.startOfDay(for: .now)
        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let invoices: [Invoice]
        if let cutoff = filter.cutoff {
            invoices = snapshot.overdueInvoices(before: cutoff.due, paidThroughExclusive: cutoff.end, currency: cutoff.currency)
        } else {
            invoices = snapshot.invoices
        }
        var paid = [UUID: Decimal]()
        for receipt in snapshot.receipts where filter.cutoff.map({ receipt.receivedAt < $0.end }) ?? true {
            paid[receipt.invoiceID, default: 0] += receipt.gross.amount
        }
        return invoices.compactMap { invoice -> Row? in
            if let interval, invoice.issued < interval.start || invoice.issued >= interval.end { return nil }
            if let project = filter.project, invoice.projectID != project { return nil }
            let received = paid[invoice.id, default: 0]
            let adjusted = invoice.adjustedAmount(before: filter.cutoff?.end)
            let status: InvoiceFilter.Status = invoice.isDraft ? .draft :
                received == adjusted ? .paid :
                invoice.due < (filter.cutoff?.due ?? today) ? .overdue : .open
            let row = Row(invoice: invoice, client: clients[invoice.companyID] ?? "Unlinked client",
                          project: projects[invoice.projectID] ?? "Reporting only", balance: invoice.isDraft ? 0 : adjusted - received,
                          status: status, linked: projects[invoice.projectID] != nil)
            // Format money only for numeric searches that did not already match text.
            if !query.isEmpty && !row.client.localizedCaseInsensitiveContains(query)
                && !row.project.localizedCaseInsensitiveContains(query)
                && !row.label.localizedCaseInsensitiveContains(query)
                && !invoice.total.currency.localizedCaseInsensitiveContains(query)
                && !row.id.uuidString.localizedCaseInsensitiveContains(query) {
                guard query.contains(where: { $0.isNumber || $0.isPunctuation }),
                      invoice.total.decimalText.localizedCaseInsensitiveContains(query) ||
                      row.amount.localizedCaseInsensitiveContains(query) ||
                      invoice.total.amount.formatted(.number.grouping(.never).precision(.fractionLength(2...38)))
                        .localizedCaseInsensitiveContains(query) else { return nil }
            }
            return row
        }.sorted(using: order)
    }

    var body: some View {
        let matches = rows
        let items = filter.status == .all ? matches : matches.filter { $0.status == filter.status }
        let invoice = snapshot.invoices.first { $0.id == focused }
        GeometryReader { proxy in
            let split = proxy.size.width >= 860
            let showList = split || invoice == nil
            VStack(spacing: 0) {
                if showList {
                    StudioHeader(title: "Invoices", subtitle: periodTitle) {
                        if filter.cutoff == nil { periodControls }
                        Menu {
                            Button("Recurring invoices…", action: recurring)
                            Button("Payment follow-ups…", action: followUps)
                        } label: { Label("Invoice tools", systemImage: "ellipsis.circle") }
                        .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
                        .help("Recurring invoices and payment follow-ups")
                        Button("New invoice", action: create).buttonStyle(.studioPrimary)
                    }
                }
                HStack(spacing: 0) {
                    if showList {
                        VStack(spacing: 0) {
                            controls(matches, items: items)
                            browser(items, compact: proxy.size.width < 760 || invoice != nil)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if let invoice {
                        if split { Divider() }
                        VStack(spacing: 0) {
                            InvoiceInspectorHeader(invoice: invoice, split: split,
                                                   paid: snapshot.receipts.filter { $0.invoiceID == invoice.id }
                                                    .reduce(Decimal.zero) { $0 + $1.gross.amount }) {
                                selected.removeAll()
                                close()
                            }
                            Divider().padding(.horizontal, 22)
                            Form { detail() }.studioForm().id(invoice.id)
                        }
                        .frame(width: split ? min(600, proxy.size.width * 0.47) : nil)
                    }
                }
                .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
                .padding(.trailing, 8).padding(.bottom, 10)
            }
            .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(red: 0.974, green: 0.98, blue: 0.99))
        }
        .sheet(isPresented: Binding(get: { previewID != nil }, set: { if !$0 { previewID = nil } })) {
            if let item = snapshot.invoices.first(where: { $0.id == previewID }),
               let client = snapshot.companies.first(where: { $0.id == item.companyID }),
               let project = snapshot.projects.first(where: { $0.id == item.projectID }) {
                VStack(spacing: 0) {
                    LiveInvoicePreview(invoice: item, company: client, project: project,
                                       zone: calendar.timeZone, savedSnapshot: snapshot)
                    HStack {
                        Spacer()
                        Button("Close") { previewID = nil }.keyboardShortcut(.cancelAction).buttonStyle(.studioSecondary)
                    }.studioFooter()
                }.frame(minWidth: 490, idealWidth: 640, minHeight: 420, idealHeight: 720)
                    .onKeyPress(.space) { previewID = nil; return .handled }
            } else {
                Button("Close unavailable preview") { previewID = nil }.keyboardShortcut(.cancelAction).padding()
            }
        }
        .onChange(of: focused, initial: true) {
            if let focused { selected = [focused] }
            else if selected.count == 1 { selected = [] }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if var sort = sortKeys[savedSort] {
                sort.order = ascending ? .forward : .reverse
                order = [sort]
            }
        }
        .onChange(of: order) {
            if var sort = order.first {
                ascending = sort.order == .forward
                sort.order = .forward
                if let match = sortKeys.first(where: { $0.value == sort }) { savedSort = match.key }
            }
        }
    }

    private func choose(_ ids: Set<UUID>, in items: [Row]) {
        selected = ids
        if ids.count == 1, let id = ids.first, let row = items.first(where: { $0.id == id }), row.linked {
            if id != focused { open(row.invoice) }
        } else if focused != nil { close() }
    }

    private var periodInterval: DateInterval? {
        try? filter.period?.interval(containing: filter.anchor, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
    }

    private var periodTitle: String {
        if filter.cutoff != nil { return "Overdue invoices" }
        guard let interval = periodInterval else { return "All dates" }
        let format = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).year()
        if filter.period == .month { return interval.start.formatted(format) }
        return interval.start.formatted(format) + " – " + interval.end.addingTimeInterval(-1).formatted(format)
    }

    private var periodControls: some View {
        HStack(spacing: 6) {
            if let interval = periodInterval {
                Button("Previous period", systemImage: "chevron.left") {
                    filter.anchor = interval.start.addingTimeInterval(-1)
                    selected.removeAll()
                    close()
                }.buttonStyle(.studioIcon).labelStyle(.iconOnly)
                Button("Next period", systemImage: "chevron.right") {
                    filter.anchor = interval.end
                    selected.removeAll()
                    close()
                }.buttonStyle(.studioIcon).labelStyle(.iconOnly)
            }
            Picker("Invoice period", selection: Binding(get: { filter.period }, set: { period in
                filter.period = period
                selected.removeAll()
                close()
            })) {
                Text("All").tag(ReportPeriod?.none)
                Text("Month").tag(ReportPeriod?.some(.month))
                Text("Quarter").tag(ReportPeriod?.some(.quarter))
                Text("Year").tag(ReportPeriod?.some(.year))
            }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
        }
    }

    private func controls(_ matches: [Row], items: [Row]) -> some View {
        let counts = matches.reduce(into: [InvoiceFilter.Status: Int]()) { $0[$1.status, default: 0] += 1 }
        let status = Binding(get: { filter.status }, set: { value in
            guard value != filter.status else { return }
            filter.status = value
            lastStatus = value
            if !items.contains(where: { $0.id == focused && (value == .all || $0.status == value) }) {
                choose([], in: items)
            }
        })
        return VStack(spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search invoices", text: $filter.query)
                        .textFieldStyle(.plain)
                        .focused($searching)
                        .help("Search by client, project, invoice number, currency or amount")
                        .onSubmit {
                            if let row = items.first(where: { selected.contains($0.id) }) ?? items.first,
                               row.linked { open(row.invoice) }
                        }
                        .onChange(of: filter.query) {
                            if !selected.isEmpty && (focused == nil || !items.contains(where: { $0.id == focused })) {
                                choose([], in: items)
                            }
                        }
                    if !filter.query.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { filter.query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.studioIcon)
                    }
                }
                .padding(.horizontal, 11).frame(minWidth: 105, maxWidth: .infinity, minHeight: 34)
                .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(
                    searching ? Color.accentColor : Color.primary.opacity(0.16), lineWidth: searching ? 2 : 1))
                Menu {
                    ForEach(["date", "due", "number", "client", "status"], id: \.self) { name in
                        Button(name.capitalized) {
                            if var key = sortKeys[name] {
                                key.order = name == "date" ? .reverse : .forward
                                order = [key]
                            }
                        }
                    }
                    Divider()
                    Button(ascending ? "Sort descending" : "Sort ascending") {
                        if var key = order.first {
                            key.order = ascending ? .reverse : .forward
                            order = [key]
                        }
                    }
                } label: {
                    Text(savedSort == "date" ? (ascending ? "Date (oldest)" : "Date (newest)") :
                            savedSort.capitalized + (ascending ? " ↑" : " ↓"))
                }.fixedSize().controlSize(.large)
                if filter.cutoff == nil {
                    Menu {
                        Picker("Status", selection: status) {
                            ForEach(InvoiceFilter.Status.allCases, id: \.self) { value in
                                let count = value == .all ? matches.count : counts[value, default: 0]
                                Text("\(value.title) (\(count))").tag(value)
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        if filter.status == .all { Image(systemName: "line.3.horizontal.decrease.circle") }
                        else { Text(filter.status.title) }
                    }.fixedSize().accessibilityLabel("Filter invoices by status, " + filter.status.title)
                }
            }
            if let cutoff = filter.cutoff {
                HStack {
                    Text("\(cutoff.currency) overdue through \(cutoff.end.addingTimeInterval(-1).accountingDate(calendar))")
                    Spacer()
                    Button("Show All") { filter = InvoiceFilter() }.buttonStyle(.studioLink)
                }
            } else if let project = snapshot.projects.first(where: { $0.id == filter.project }) {
                HStack {
                    Text(project.name).lineLimit(1)
                    Spacer()
                    Button("All Projects") { filter.project = nil }.buttonStyle(.studioLink)
                }
            }
        }.padding(16)
    }

    private func browser(_ items: [Row], compact: Bool) -> some View {
        let active = items.filter { selected.contains($0.id) }
        let current = active.first
        return VStack(spacing: 0) {
            if items.isEmpty {
                ContentUnavailableView {
                    Label(snapshot.invoices.isEmpty ? "Your first invoice" : "No matching invoices", systemImage: "doc.text.magnifyingglass")
                } description: {
                    Text(snapshot.invoices.isEmpty ? "Start with a client and project, then save a draft." : "Try another search or clear the filters.")
                } actions: {
                    if snapshot.invoices.isEmpty {
                        Button(snapshot.projects.isEmpty ? "Set Up Client and Project" : "New Invoice…", action: create)
                            .buttonStyle(.studioPrimary)
                    } else {
                        Button("Clear Filters") { lastStatus = .all; filter = InvoiceFilter(); choose([], in: items) }.buttonStyle(.studioLink)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(items, selection: Binding(get: { selected }, set: { choose($0, in: items) }),
                      sortOrder: $order, columnCustomization: $columns) {
                    TableColumn("Invoice", value: \.label) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.label).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(row.label)

                        }
                    }.width(min: 72, ideal: 108).customizationID("invoice")
                    TableColumn("Client", value: \.client) { row in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.client).fontWeight(.medium)
                            Text(row.project).foregroundStyle(.secondary).font(.callout)
                        }.lineLimit(1).help(row.client + " · " + row.project)
                    }.width(min: 90, ideal: 150).customizationID("client")
                    TableColumn("Status", value: \.state) { row in
                            InvoiceBadge(status: row.status)
                    }.width(min: 78, ideal: 85).customizationID("status")
                    if !compact {
                        TableColumn("Date", value: \.issued) { row in
                            Text(row.issued.accountingDate(calendar))
                        }.width(min: 88, ideal: 105).customizationID("date")
                        TableColumn("Due", value: \.due) { row in
                            Text(row.due.accountingDate(calendar))
                        }.width(min: 88, ideal: 105).customizationID("due")
                    }
                    TableColumn("Amount") { row in
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(row.amount).fontWeight(.semibold)
                            if row.balance > 0 && row.balance != row.invoice.total.amount {
                                Text("\(row.balance.displayAmount) due").font(.callout).foregroundStyle(.secondary)
                            }
                        }.monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing).help(row.amount)
                    }.width(min: 102, ideal: 124).customizationID("amount")
                }
                .environment(\.defaultMinListRowHeight, 49)
                .font(.system(size: 14))
                .alternatingRowBackgrounds(.disabled)
                .onKeyPress(.space) {
                    guard active.count == 1, let current, current.linked else { return .ignored }
                    previewID = current.id
                    return .handled
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if ids.count == 1, let row = items.first(where: { ids.contains($0.id) }), row.linked {
                        Button("Open Invoice") { open(row.invoice) }
                        Button("Preview PDF") { previewID = row.id }
                    }
                } primaryAction: { ids in
                    if ids.count == 1, let row = items.first(where: { ids.contains($0.id) }), row.linked { open(row.invoice) }
                }
            }
            Divider()
            HStack {
                Text(items.count == 1 ? "1 invoice" : "\(items.count) invoices").foregroundStyle(.secondary)
                Spacer()
                if let current, !current.linked { Text("This older invoice has no linked project.").foregroundStyle(.secondary) }
                if active.count > 1 {
                    Text("\(active.count) selected · \(active.count { $0.status == .overdue }) overdue")
                    Button("Clear Selection") { choose([], in: items) }.buttonStyle(.studioLink)
                } else if let current, current.linked {
                    Button("Preview PDF") { previewID = current.id }.buttonStyle(.studioLink).help("Preview PDF (Space)")
                } else if focused == nil && !items.isEmpty {
                    Text("Select an invoice to view details").foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }

    }
}

extension Decimal {
    var displayAmount: String { formatted(.number.precision(.fractionLength(2...38))) }
}
