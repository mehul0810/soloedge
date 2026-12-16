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
    let createInvoice: () -> Void
    let showOverdue: (Date, Date, String) -> Void
    @State private var showAll = false
    @State private var period = ReportPeriod.month

    private struct Summary {
        let interval: DateInterval
        let report: BusinessReport
        let previous: BusinessReport?
        let comparison: String
    }

    private struct Activity {
        let date: Date
        let title: String
        let kind: String
        let state: String
        let money: Money
        let result: RecordSearch.Result
    }

    private var currencies: [String] {
        Set(snapshot.invoices.map(\.total.currency))
            .union(snapshot.expenses.map(\.money.currency))
            .union(snapshot.payouts.map(\.bankAmount.currency))
            .union(snapshot.retainers.map(\.amountPerTerm.currency)).sorted()
    }

    var body: some View {
        let codes = currencies
        let currency = codes.contains(selection) ? selection : codes.first ?? ""
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StudioHeader(title: "Overview", subtitle: periodTitle(anchor)) {
                    Picker("Period", selection: $period) {
                        Text("Month").tag(ReportPeriod.month)
                        Text("Quarter").tag(ReportPeriod.quarter)
                        Text("Year").tag(ReportPeriod.year)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 216).controlSize(.large)
                    Button("New invoice", action: createInvoice).buttonStyle(StudioPrimary())
                }
                if codes.isEmpty {
                    onboarding
                } else if let summary = try? summarize() {
                    dashboard(summary, currency, codes)
                        .padding(.horizontal, 10)
                } else {
                    rangeMenu(subtitle: periodTitle(anchor))
                    ContentUnavailableView("Could not calculate the overview", systemImage: "exclamationmark.triangle",
                                           description: Text("Check the selected period and amounts in Reports."))
                    Button("Open Reports") { navigate(.reports) }
                }
            }
            .frame(maxWidth: 1220, alignment: .leading)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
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
                Button(ready ? "Open Invoices" : needsClient ? "Add a Client" : "Add a Project") {
                    navigate(ready ? .invoices : needsClient ? .clients : .projects)
                }.buttonStyle(StudioPrimary())
                Button("Record Expense") { navigate(.expenses) }
            }
            Divider()
            Button("Open Import & Backup") { navigate(.transfers) }.buttonStyle(.link)
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private var monthCount: Int { period == .month ? 1 : period == .quarter ? 3 : 12 }

    private var dateStyle: Date.FormatStyle {
        Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    }

    private func periodTitle(_ date: Date) -> String {
        guard period != .month,
              let full = try? period.interval(containing: date, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
        else { return date.formatted(dateStyle.month(.wide).year()) }
        let style = dateStyle.month(.abbreviated).year()
        return full.start.formatted(style) + " – " + full.end.addingTimeInterval(-1).formatted(style)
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
        if let date = calendar.date(byAdding: .month, value: offset * monthCount, to: anchor) { anchor = date }
    }

    private func summarize() throws -> Summary {
        let ledger = try snapshot.reconciledLedger()
        let full = try period.interval(containing: anchor, in: calendar.timeZone, fiscalYearStartMonth: fiscalMonth)
        guard let tomorrow = calendar.dateInterval(of: .day, for: .now)?.end else { throw LedgerError.invalidDates }
        let future = full.start >= tomorrow
        let span = DateInterval(start: full.start, end: future ? full.end : min(full.end, tomorrow))
        let current = try ledger.report(span)
        if future { return Summary(interval: span, report: current, previous: nil, comparison: "Future records") }

        // Compare a partial period to the same elapsed month and day, clamping
        // at month end (e.g. March 31 versus February 28).
        let start = try AccountingCalendar.monthStart(-monthCount, from: full.start, in: calendar)
        var end = full.start
        var label = periodTitle(start)
        if span.end < full.end {
            guard let day = calendar.date(byAdding: .month, value: -monthCount, to: span.end.addingTimeInterval(-1)),
                  let cutoff = calendar.dateInterval(of: .day, for: day)?.end else { throw LedgerError.invalidDates }
            end = min(cutoff, full.start)
            label = start.formatted(dateStyle.month(.abbreviated).day()) + " – " + day.formatted(dateStyle.month(.abbreviated).day())
        } else if period == .month {
            label = start.formatted(dateStyle.month(.abbreviated).year())
        }
        return Summary(interval: span, report: current,
                       previous: try? ledger.report(DateInterval(start: start, end: end)), comparison: label)
    }

    private func dashboard(_ summary: Summary, _ currency: String, _ codes: [String]) -> some View {
        let span = summary.interval
        let activities = activity(in: currency, span: span)
        let recent = activities.filter { $0.date >= span.start && $0.date < span.end }
        return VStack(alignment: .leading, spacing: 22) {
            metrics(summary, currency)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    trend(summary, currency, codes).frame(minWidth: 410)
                    Divider()
                    attention(summary, currency).frame(minWidth: 200, maxWidth: 245)
                }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 20) {
                    trend(summary, currency, codes)
                    Divider()
                    attention(summary, currency)
                }
            }
            Divider()
            activityList(recent, currency)
            if recent.isEmpty, let last = activities.first, last.date < span.start || last.date >= span.end {
                Button("View \(periodTitle(last.date))") { anchor = last.date }.buttonStyle(.link)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 18)
        .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func metrics(_ summary: Summary, _ currency: String) -> some View {
        let current = summary.report.cashActivity[currency]
        let prior = summary.previous?.cashActivity[currency]
        return HStack(alignment: .top, spacing: 20) {
            metric("Collected", summary.report.invoiceTotals[currency]?.received,
                   summary.previous?.invoiceTotals[currency]?.received, summary, currency, .payments)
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
        return Button { navigate(page) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.system(size: 15, weight: .medium))
                Text(money(amount, currency)).font(.system(size: 36, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.45).help("\(currency) \(amount.displayAmount)")
                if summary.previous != nil {
                    HStack(spacing: 4) {
                        if before > 0 {
                            let change = (amount - before) / before
                            Text(change.formatted(.percent.precision(.fractionLength(0...1)).sign(strategy: .always())))
                                .foregroundStyle(page == .payments && change > 0 ? Color(red: 0, green: 0.48, blue: 0.37) : .secondary)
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
        .buttonStyle(OverviewButtonStyle())
        .help(page == .reports ? "Bank deposits less expenses · Open Reports" : "Open " + page.rawValue)
    }

    private func money(_ amount: Decimal, _ currency: String) -> String {
        let symbol = ["USD": "$", "INR": "₹", "GBP": "£", "EUR": "€"][currency] ?? currency + " "
        return (amount < 0 ? "−" : "") + symbol + abs(amount).displayAmount
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 21, weight: .bold)).accessibilityAddTraits(.isHeader)
    }

    private func trend(_ summary: Summary, _ currency: String, _ codes: [String]) -> some View {
        let span = summary.interval
        let end = span.end.addingTimeInterval(-1)
        let range = span.start.formatted(dateStyle.month(.abbreviated).day()) + " – " + end.formatted(dateStyle.month(.abbreviated).day().year())
        let points = flowPoints(span, currency)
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
                    Button("View Payments") { navigate(.payments) }.buttonStyle(.link)
                }.frame(maxWidth: .infinity).frame(height: 180)
            }
        }
    }

    // Cumulative bank activity. Processor receipts enter cash only through their deposit.
    private func flowPoints(_ span: DateInterval, _ currency: String) -> [FlowPoint] {
        var incoming: [Date: Decimal] = [:], outgoing: [Date: Decimal] = [:]
        func inside(_ date: Date) -> Bool { date >= span.start && date < span.end }
        for item in snapshot.receipts where item.reference.source.kind == .directBank && item.gross.currency == currency && inside(item.receivedAt) {
            incoming[calendar.startOfDay(for: item.receivedAt), default: 0] += item.net
        }
        for item in snapshot.payouts where item.bankAmount.currency == currency && inside(item.depositedAt) {
            incoming[calendar.startOfDay(for: item.depositedAt), default: 0] += item.bankAmount.amount
        }
        for item in snapshot.expenses where item.money.currency == currency && inside(item.date) {
            outgoing[calendar.startOfDay(for: item.date), default: 0] += item.money.amount
        }
        var points: [FlowPoint] = []
        var deposits = Decimal.zero, expenses = Decimal.zero
        var day = span.start
        while day < span.end {
            deposits += incoming[day, default: 0]
            expenses += outgoing[day, default: 0]
            guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
            if period == .month || next >= span.end || (period == .quarter && calendar.component(.weekday, from: next) == calendar.firstWeekday)
                || (period == .year && calendar.component(.day, from: next) == 1) {
                let style = period == .year ? dateStyle.month(.abbreviated) : dateStyle.month(.abbreviated).day()
                points.append(FlowPoint(id: day.formatted(style), title: day.accountingDate(calendar),
                                        deposits: deposits, expenses: expenses))
            }
            day = next
        }
        return points
    }

    private func attention(_ summary: Summary, _ currency: String) -> some View {
        let span = summary.interval
        let cutoff = min(span.end, calendar.startOfDay(for: .now))
        let due = snapshot.overdueInvoices(before: cutoff, paidThroughExclusive: span.end, currency: currency)
        let totals = summary.report.invoiceTotals[currency]
        return VStack(alignment: .leading, spacing: 12) {
            heading("Needs attention")
            if span.start <= Date.now {
                HStack(spacing: 8) {
                    if !due.isEmpty {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityHidden(true)
                    }
                    Text(due.isEmpty ? "No overdue invoices" : "\(due.count) \(due.count == 1 ? "invoice" : "invoices") overdue")
                        .font(.system(size: 16, weight: .semibold))
                }
                Button("Review invoices") { showOverdue(cutoff, span.end, currency) }.buttonStyle(.link)
            }
            Divider()
            balance("Billed", totals?.invoiced ?? 0) { navigate(.invoices) }
            balance("Outstanding", totals?.outstanding ?? 0) { navigate(.invoices) }
            balance("Pending payouts", summary.report.pendingPayouts[currency, default: 0]) { navigate(.payouts) }
            if snapshot.retainers.isEmpty {
                Button("Set up retainers") { navigate(.retainers) }.buttonStyle(.link)
            } else {
                balance("Monthly recurring", summary.report.closingMRR[currency, default: 0]) { navigate(.retainers) }
            }
            Button("Open Reports") { navigate(.reports) }.buttonStyle(.link)
        }
    }

    private func balance(_ title: String, _ amount: Decimal, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(amount.displayAmount).fontWeight(.semibold).monospacedDigit().multilineTextAlignment(.trailing)
            }.contentShape(Rectangle())
        }.buttonStyle(OverviewButtonStyle())
    }

    private func activityList(_ rows: [Activity], _ currency: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                heading(showAll ? "Activity" : "Recent activity")
                Spacer()
                if rows.count > 5 {
                    Button(showAll ? "Show less" : "View all (\(rows.count))") { showAll.toggle() }.buttonStyle(.link)
                }
            }
            if rows.isEmpty {
                Text("No \(currency) activity for \(periodTitle(anchor)).").foregroundStyle(.secondary)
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
                        let entry = rows[index]
                        let signed = entry.kind == "Expense" ? -entry.money.amount : entry.money.amount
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
                        }.buttonStyle(OverviewButtonStyle())
                    }
                }
            }
        }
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

    private func activity(in currency: String, span: DateInterval) -> [Activity] {
        let names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        let clients = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { ($0.id, names[$0.companyID] ?? "Unlinked client") })
        var paid: [UUID: Decimal] = [:]
        var rows = [Activity]()
        for receipt in snapshot.receipts where receipt.gross.currency == currency {
            if receipt.receivedAt < span.end { paid[receipt.invoiceID, default: 0] += receipt.gross.amount }
            rows.append(Activity(date: receipt.receivedAt, title: (clients[receipt.invoiceID] ?? "Unlinked client") + " · " + receipt.reference.source.platform,
                                 kind: "Payment", state: "Received", money: receipt.gross,
                                 result: .init(page: .payments, title: receipt.reference.externalID, transaction: receipt.reference)))
        }
        let cutoff = min(span.end, calendar.startOfDay(for: .now))
        for invoice in snapshot.invoices where invoice.total.currency == currency {
            let title = invoice.number.map { "Invoice " + $0 } ?? "Invoice"
            let received = paid[invoice.id, default: 0]
            let state = invoice.isDraft ? "Draft" : received >= invoice.adjustedAmount(before: span.end) ? "Settled" :
                invoice.due < cutoff ? "Overdue" : received > 0 ? "Partial" : "Issued"
            rows.append(Activity(date: invoice.issued, title: title + " · " + (clients[invoice.id] ?? "Unlinked client"),
                                 kind: "Invoice", state: state, money: invoice.total,
                                 result: .init(page: .invoices, title: title, company: invoice.companyID, project: invoice.projectID, invoice: invoice.id)))
        }
        for expense in snapshot.expenses where expense.money.currency == currency {
            rows.append(Activity(date: expense.date, title: expense.memo ?? expense.categoryName, kind: "Expense", state: "—",
                                 money: expense.money, result: .init(page: .expenses, title: expense.memo ?? "Expense", expense: expense.id)))
        }
        for payout in snapshot.payouts where payout.bankAmount.currency == currency {
            rows.append(Activity(date: payout.depositedAt, title: payout.reference.source.platform,
                                 kind: "Payout", state: "Deposited", money: payout.bankAmount,
                                 result: .init(page: .payouts, title: payout.reference.externalID, transaction: payout.reference)))
        }
        return rows.sorted { $0.date > $1.date }
    }
}

private struct OverviewButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.accentColor.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0),
                        in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovered = $0 }
    }
}

private struct FlowPoint: Identifiable {
    let id: String
    let title: String
    let deposits: Decimal
    let expenses: Decimal
    var net: Decimal { deposits - expenses }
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
