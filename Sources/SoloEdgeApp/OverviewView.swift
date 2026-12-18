import Charts
import LedgerCore
import SwiftUI

struct OverviewView: View {
    let snapshot: LedgerSnapshot
    let navigate: (WorkspacePage) -> Void
    @Environment(\.calendar) private var calendar
    @Binding var anchor: Date
    @Binding var selection: String
    let openRecord: (RecordSearch.Result) -> Void
    let fiscalMonth: Int
    let actions: WorkspaceActions
    let business: BusinessProfile
    let createProjectInvoice: () -> Void
    let drafts: () -> Void
    let renewals: () -> Void
    @State private var activityFilter: WorkspacePage?
    private enum Breakdown: String, Identifiable {
        case billed = "Billed", outstanding = "Outstanding"
        var id: Self { self }
    }
    @State private var breakdown: Breakdown?
    @State private var pending: DailyReview?
    let showOverdue: (Date, Date, String) -> Void
    @State private var showAll = false
    @State private var period = ReportPeriod.month

    private typealias Summary = OverviewQuery.Summary
    @State private var loaded: (query: OverviewQuery, result: OverviewQuery.Result?)?

    private var query: OverviewQuery {
        OverviewQuery(revision: snapshot.revision, anchor: anchor, calendar: calendar, period: period,
                      fiscalMonth: fiscalMonth, selection: selection, today: calendar.startOfDay(for: .now))
    }

    private struct Activity {
        let date: Date
        let title: String
        let kind: String
        let state: String
        let money: Money
        let result: RecordSearch.Result
    }

    var body: some View {
        let request = query
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StudioHeader(title: "Overview", subtitle: request.periodTitle(anchor)) {
                    Picker("Period", selection: $period) {
                        Text("Month").tag(ReportPeriod.month)
                        Text("Quarter").tag(ReportPeriod.quarter)
                        Text("Year").tag(ReportPeriod.year)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 216).controlSize(.large)
                    Menu {
                        Button("Invoice", action: actions.newInvoice)
                        Button("Invoice for a new project…", action: createProjectInvoice)
                        Button("Expense", action: actions.newExpense)
                        Divider()
                        Button("Client", action: actions.newClient)
                        Button("Project", action: actions.newProject)
                        Button("Retainer…") { navigate(.retainers) }
                    } label: { Text("New").fontWeight(.semibold).padding(.horizontal, 8) }
                    .menuStyle(.button).buttonStyle(.studioPrimary)
                }
                if let loaded, loaded.query == request {
                    switch loaded.result {
                    case .empty: onboarding
                    case let .ready(summary, data, currency, codes):
                        dashboard(summary, currency, codes, data).padding(.horizontal, 10)
                    case nil:
                        rangeMenu(subtitle: request.periodTitle(anchor))
                        ContentUnavailableView("Could not calculate the overview", systemImage: "exclamationmark.triangle",
                                               description: Text("Check the selected period and amounts in Reports."))
                        Button("Open Reports") { navigate(.reports) }.buttonStyle(.studioLink)
                    }
                } else {
                    ProgressView("Calculating overview…").frame(maxWidth: .infinity).padding()
                }
            }
            .frame(maxWidth: 1220, alignment: .leading)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .task(id: request) {
            let work = Task.detached(priority: .userInitiated) { [snapshot] in
                try request.load(snapshot)
            }
            let result = await withTaskCancellationHandler {
                try? await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            loaded = (request, result)
        }
        .task(id: DailyReview.Key(revision: snapshot.revision, day: request.today, calendar: calendar, business: business)) {
            let work = Task.detached(priority: .utility) { [snapshot, calendar, business] in
                DailyReview(snapshot, calendar: calendar, business: business)
            }
            let review = await work.value
            if !Task.isCancelled { pending = review }
        }
        .onChange(of: anchor) { showAll = false }
        .onChange(of: period) { showAll = false }
        .onChange(of: selection) { showAll = false }
    }

    private var onboarding: some View {
        let ready = !snapshot.projects.isEmpty
        let needsClient = snapshot.companies.isEmpty
        return VStack(alignment: .leading, spacing: 16) {
            heading(ready ? "Create your first invoice" : "Set up your workspace")
            Text(ready ? "Save a draft, then mark it as issued when it should count toward your billed total."
                       : "Add a client and project to start invoicing. You can record business expenses at any time.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(ready ? "New invoice" : needsClient ? "Set up first invoice" : "Add a project and invoice") {
                    actions.newInvoice()
                }.buttonStyle(.studioPrimary)
                Button("Record Expense", action: actions.newExpense).buttonStyle(.studioSecondary)
            }
            Divider()
            Button("Open Import & Backup") { navigate(.transfers) }.buttonStyle(.studioLink)
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func rangeMenu(subtitle: String) -> some View {
        HStack(spacing: 6) {
            Text(subtitle).font(.callout.weight(.medium)).monospacedDigit()
            Menu {
                Button("Previous period") { move(-1) }
                Button("Today") { anchor = .now }
                Button("Next period") { move(1) }
            } label: {
                Label("Change reporting period", systemImage: "chevron.down")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Change reporting period")
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(Capsule().strokeBorder(.primary.opacity(0.15)))
    }

    private func move(_ offset: Int) {
        if let date = calendar.date(byAdding: .month, value: offset * query.monthCount, to: anchor) { anchor = date }
    }

    private func dashboard(_ summary: Summary, _ currency: String, _ codes: [String], _ data: OverviewData) -> some View {
        return VStack(alignment: .leading, spacing: 22) {
            metrics(summary, currency)
            if activityFilter != nil { activityList(data, currency) }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    trend(summary, currency, codes, data.points).frame(minWidth: 410)
                    Divider()
                    attention(summary, currency, data).frame(minWidth: 200, maxWidth: 245)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 20) {
                    trend(summary, currency, codes, data.points)
                    Divider()
                    attention(summary, currency, data)
                }
            }
            Divider()
            if activityFilter == nil { activityList(data, currency) }
            if !data.leaders.isEmpty {
                Divider()
                heading("Top clients by collections · " + currency)
                ForEach(data.leaders) { client in
                    Button {
                        openRecord(.init(page: .clients, title: client.name, company: client.id))
                    } label: {
                        HStack {
                            Text(client.name)
                            Spacer()
                            Text(money(client.amount, currency)).monospacedDigit().fontWeight(.semibold)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.buttonStyle(.studioRow)
                }
            }
            if data.entries.isEmpty, let last = data.latest {
                Button("View \(query.periodTitle(last))") { anchor = last }.buttonStyle(.studioLink)
            }
        }
        .sheet(item: $breakdown) { kind in
            let rows = data.balanceRows(currency: currency, outstanding: kind == .outstanding)
            VStack(spacing: 0) {
                StudioSheetHeader(title: kind.rawValue + " · " + currency,
                                  subtitle: kind == .outstanding ? "At " + data.span.end.addingTimeInterval(-1).accountingDate(calendar) : query.periodTitle(anchor))
                List(rows, id: \.0.id) { invoice, amount in
                    let linked = snapshot.projects.contains { $0.id == invoice.projectID }
                    Button {
                        breakdown = nil
                        openRecord(.init(page: .invoices, title: invoice.number ?? "Invoice",
                                         company: invoice.companyID, project: invoice.projectID, invoice: invoice.id))
                    } label: {
                        HStack {
                            Text(invoice.number ?? String(invoice.id.uuidString.prefix(8)))
                            Text(data.client(invoice.id)).foregroundStyle(.secondary)
                            Spacer()
                            Text(money(amount, currency)).monospacedDigit()
                        }.padding(.vertical, 6)
                    }.buttonStyle(.studioRow).disabled(!linked)
                }.overlay { if rows.isEmpty { Text("No matching balances").foregroundStyle(.secondary) } }
                HStack {
                    Spacer()
                    Button("Done") { breakdown = nil }.buttonStyle(.studioPrimary).keyboardShortcut(.cancelAction)
                }.studioFooter()
            }.frame(width: 560, height: 450)
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func metrics(_ summary: Summary, _ currency: String) -> some View {
        let current = summary.report.cashActivity[currency]
        let prior = summary.previous?.cashActivity[currency]
        return HStack(alignment: .top, spacing: 20) {
            metric("Collected", summary.report.invoiceTotals[currency]?.received,
                   summary.previous?.invoiceTotals[currency]?.received, summary, currency, .invoices)
            Divider()
            metric("Expenses", current?.expenses, prior?.expenses, summary, currency, .expenses)
            Divider()
            metric("Net cash", current?.net, prior?.net, summary, currency, .reports)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ name: String, _ value: Decimal?, _ previous: Decimal?, _ summary: Summary,
                        _ currency: String, _ page: WorkspacePage) -> some View {
        let amount = value ?? 0
        let before = previous ?? 0
        return Button { activityFilter = page; showAll = false } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.system(size: 15, weight: .medium))
                Text(money(amount, currency)).font(.system(size: 36, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.45).help("\(currency) \(amount.displayAmount)")
                if summary.previous != nil {
                    HStack(spacing: 4) {
                        if before > 0 {
                            let change = (amount - before) / before
                            Text(change.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always())))
                                .foregroundStyle(page == .invoices && change > 0 ? Color(red: 0, green: 0.48, blue: 0.37) : .secondary)
                                .fontWeight(.semibold)
                        } else {
                            Text(money(before, currency)).fontWeight(.medium)
                        }
                        Text((before > 0 ? "vs " : "in ") + summary.comparison).foregroundStyle(.secondary)
                    }
                    .font(.callout).minimumScaleFactor(0.8).lineLimit(2)
                    .help("Previous period · \(currency) \(before.displayAmount)")
                } else if summary.interval.start > .now {
                    Text("Future records").foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.studioRow)
        .help("Show records for " + name)
    }

    private func money(_ amount: Decimal, _ currency: String) -> String {
        let symbol = ["USD": "$", "INR": "₹", "GBP": "£", "EUR": "€"][currency] ?? currency + " "
        return (amount < 0 ? "−" : "") + symbol + abs(amount).displayAmount
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 21, weight: .bold)).accessibilityAddTraits(.isHeader)
    }

    private func trend(_ summary: Summary, _ currency: String, _ codes: [String], _ points: [FlowPoint]) -> some View {
        let span = summary.interval
        let end = span.end.addingTimeInterval(-1)
        let dateStyle = query.dateStyle
        let range = span.start.formatted(dateStyle.month(.abbreviated).day()) + " – " + end.formatted(dateStyle.month(.abbreviated).day().year())
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    heading("Cash flow")
                    if codes.count > 1 {
                        Picker("Currency", selection: Binding(get: { currency }, set: { selection = $0 })) {
                            ForEach(codes, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().fixedSize().controlSize(.small)
                    } else {
                        Text(currency).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                rangeMenu(subtitle: range)
            }
            if points.contains(where: { $0.deposits > 0 || $0.expenses > 0 }) {
                FlowChart(points: points, currency: currency)
                    .id(span.start)
            } else {
                VStack(spacing: 8) {
                    Text("No bank deposits or expenses in this period.").foregroundStyle(.secondary)
                    Button("View invoices") { navigate(.invoices) }.buttonStyle(.studioLink)
                }.frame(maxWidth: .infinity).frame(height: 180)
            }
        }
    }

    private func attention(_ summary: Summary, _ currency: String, _ data: OverviewData) -> some View {
        let span = summary.interval
        let due = data.overdueCount
        let totals = summary.report.invoiceTotals[currency]
        return VStack(alignment: .leading, spacing: 12) {
            heading("Needs attention")
            if span.start <= Date.now {
                HStack(spacing: 8) {
                    if due > 0 {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityHidden(true)
                    }
                    Text(due == 0 ? "No overdue invoices" : "\(due) \(due == 1 ? "invoice" : "invoices") overdue")
                        .font(.system(size: 16, weight: .semibold))
                }
                Button("Review invoices") { showOverdue(data.cutoff, span.end, currency) }.buttonStyle(.studioLink)
            }
            Divider()
            balance("Billed", totals?.invoiced ?? 0) { breakdown = .billed }
            balance("Outstanding", totals?.outstanding ?? 0) { breakdown = .outstanding }
            if snapshot.retainers.isEmpty {
                Button("Set up retainers") { navigate(.retainers) }.buttonStyle(.studioLink)
            } else {
                balance("Monthly recurring", summary.report.closingMRR[currency, default: 0]) { navigate(.retainers) }
            }
            Button("Open Reports") { navigate(.reports) }.buttonStyle(.studioLink)
            if let pending {
                Divider()
                Text("Today · All currencies").font(.callout).foregroundStyle(.secondary)
                if pending.drafts > 0 {
                    Button("Drafts (\(pending.drafts))", action: drafts).buttonStyle(.studioLink)
                }
                Button("Recurring invoices" + (pending.recurring.map { " (\($0) due)" } ?? ""), action: actions.recurring)
                    .buttonStyle(.studioLink)
                if pending.renewals > 0 {
                    Button("Expense renewals (\(pending.renewals) due)", action: renewals).buttonStyle(.studioLink)
                }
                Button("Review follow-ups", action: actions.followUps).buttonStyle(.studioLink)
            }
        }
    }

    private func balance(_ title: String, _ amount: Decimal, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(amount.displayAmount).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing)
            }.contentShape(Rectangle())
        }.buttonStyle(.studioRow)
    }

    private func activityList(_ data: OverviewData, _ currency: String) -> some View {
        let rows = activityFilter == nil ? data.entries : data.entries.filter { row in
            switch (activityFilter, row.source) {
            case (nil, _), (.invoices, .payment), (.expenses, .expense), (.reports, .expense), (.reports, .payout): true
            case (.reports, .payment(let i)): data.snapshot.receipts[i].reference.source.kind == .directBank
            default: false
            }
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let activityFilter {
                    heading(activityFilter == .reports ? "Net cash" : activityFilter == .expenses ? "Expenses" : "Collected")
                    Button("Close") { self.activityFilter = nil; showAll = false }.buttonStyle(.studioLink)
                } else { heading(showAll ? "Activity" : "Recent activity") }
                Spacer()
                if rows.count > 5 {
                    Button(showAll ? "Show less" : "View all (\(rows.count))") { showAll.toggle() }.buttonStyle(.studioLink)
                }
            }
            if rows.isEmpty {
                Text("No \(currency) activity for \(query.periodTitle(anchor)).").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Text("Date").frame(width: 94, alignment: .leading)
                    Text("Description").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Type").frame(width: 75, alignment: .leading)
                    Text("Status").frame(width: 86, alignment: .leading)
                    Text("Amount (\(currency))").frame(width: 115, alignment: .trailing)
                }.font(.callout).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                LazyVStack(spacing: 0) {
                    ForEach(0..<(showAll ? rows.count : min(rows.count, 5)), id: \.self) { index in
                        let entry = activity(rows[index].source, in: data)
                        let signed = signedAmount(rows[index].source, in: data, entry: entry)
                        Divider()
                        Button { openRecord(entry.result) } label: {
                            HStack(spacing: 10) {
                                Text(entry.date.accountingDate(calendar)).frame(width: 94, alignment: .leading)
                                Text(entry.title).lineLimit(1).help(entry.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(entry.kind).frame(width: 75, alignment: .leading)
                                status(entry.state).frame(width: 86, alignment: .leading)
                                Text(money(signed, currency)).fontWeight(.semibold).monospacedDigit()
                                    .frame(width: 115, alignment: .trailing)
                            }.padding(.vertical, 10).contentShape(Rectangle())
                        }.buttonStyle(.studioRow)
                    }
                }
            }
        }
    }

    private func signedAmount(_ source: OverviewData.Source, in data: OverviewData, entry: Activity) -> Decimal {
        if case .expense = source { return -entry.money.amount }
        if activityFilter == .reports, case .payment(let index) = source { return data.snapshot.receipts[index].net }
        return entry.money.amount
    }

    private func status(_ label: String) -> some View {
        let color: Color = switch label {
        case "Received", "Deposited", "Settled": Color(red: 0, green: 0.42, blue: 0.24)
        case "Overdue": Color(red: 0.64, green: 0.26, blue: 0.02)
        default: .secondary
        }
        return Text(label).font(.callout.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(label == "—" ? 0 : 0.1), in: RoundedRectangle(cornerRadius: 5))
    }

    private func activity(_ source: OverviewData.Source, in data: OverviewData) -> Activity {
        switch source {
        case .payment(let index):
            let receipt = data.snapshot.receipts[index]
            return Activity(date: receipt.receivedAt, title: data.client(receipt.invoiceID) + " · " + receipt.reference.source.platform,
                            kind: "Payment", state: "Received", money: receipt.gross,
                            result: .init(page: .corrections, title: receipt.reference.externalID, receipt: receipt.reference))
        case .invoice(let index):
            let invoice = data.snapshot.invoices[index]
            let title = invoice.number.map { "Invoice " + $0 } ?? "Invoice"
            return Activity(date: invoice.issued, title: title + " · " + data.client(invoice.id),
                            kind: "Invoice", state: data.state(invoice), money: invoice.total,
                            result: .init(page: .invoices, title: title, company: invoice.companyID, project: invoice.projectID, invoice: invoice.id))
        case .expense(let index):
            let expense = data.snapshot.expenses[index]
            return Activity(date: expense.date, title: expense.memo ?? expense.categoryName, kind: "Expense", state: "—",
                            money: expense.money, result: .init(page: .expenses, title: expense.memo ?? "Expense", expense: expense.id))
        case .payout(let index):
            let payout = data.snapshot.payouts[index]
            return Activity(date: payout.depositedAt, title: payout.reference.source.platform,
                            kind: "Payout", state: "Deposited", money: payout.bankAmount,
                            result: .init(page: .corrections, title: payout.reference.externalID, payout: payout.reference))
        }
    }
}

private struct FlowChart: View {
    let points: [FlowPoint]
    let currency: String
    @State private var hover: String?
    @State private var cursor: String?
    private let cobalt = InvoiceStudio.cobalt

    var body: some View {
        let selected = hover ?? cursor ?? points.last?.id
        let ticks = points.enumerated().compactMap { $0.offset.isMultiple(of: max(1, (points.count + 6) / 7)) ? $0.element.id : nil }
        VStack(alignment: .leading, spacing: 8) {
            Chart(points) { point in
                AreaMark(x: .value("Date", point.id), y: .value("Net cash", point.net))
                    .foregroundStyle(LinearGradient(colors: [cobalt.opacity(0.23), cobalt.opacity(0.02)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Date", point.id), y: .value("Net cash", point.net))
                    .foregroundStyle(cobalt).lineStyle(StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                if point.id == selected {
                    RuleMark(x: .value("Selected", point.id))
                        .foregroundStyle(cobalt.opacity(0.4)).lineStyle(StrokeStyle(dash: [3, 3]))
                    PointMark(x: .value("Date", point.id), y: .value("Net cash", point.net)).foregroundStyle(cobalt)
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) {
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartXAxis {
                AxisMarks(values: ticks) { AxisGridLine(); AxisValueLabel() }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let location) = phase, let plot = proxy.plotFrame,
                              geometry[plot].contains(location) else { hover = nil; return }
                        hover = proxy.value(atX: location.x - geometry[plot].minX, as: String.self)
                    }
                }
            }
            .frame(height: 163)
            .focusable()
            .onMoveCommand { direction in
                guard direction == .left || direction == .right else { return }
                let index = points.firstIndex { $0.id == (hover ?? cursor) } ?? points.count - 1
                hover = nil
                cursor = points[min(points.count - 1, max(0, index + (direction == .left ? -1 : 1)))].id
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Cumulative net bank cash in " + currency)
            .accessibilityValue(points.map { "\($0.title), net \($0.net)" }.joined(separator: ". "))
            if let point = points.first(where: { $0.id == selected }) {
                HStack {
                    Text(point.id).fontWeight(.medium)
                    Text("Deposits " + point.deposits.displayAmount)
                    Text("Expenses " + point.expenses.displayAmount)
                    Text("Net " + point.net.displayAmount).foregroundStyle(cobalt).fontWeight(.semibold)
                }.font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

private struct DailyReview: Sendable {
    struct Key: Equatable {
        let revision: UUID
        let day: Date
        let calendar: Calendar
        let business: BusinessProfile
    }
    let drafts: Int
    let recurring: Int?
    let renewals: Int

    init(_ snapshot: LedgerSnapshot, calendar: Calendar, business: BusinessProfile) {
        let now = Date.now
        let end = calendar.dateInterval(of: .day, for: now)?.end ?? now
        drafts = snapshot.invoices.count(where: { $0.isDraft })
        recurring = try? snapshot.billingProposals(at: now, calendar: calendar, business: business)
            .count(where: { $0.draft.issued < end })
        renewals = snapshot.latestRecurringExpenses.count {
            guard let date = $0.schedule?.nextDate(in: calendar) else { return false }
            return date < end
        }
    }
}
