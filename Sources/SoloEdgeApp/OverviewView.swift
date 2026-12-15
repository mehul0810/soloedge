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


    private struct Month {
        let start: Date
        let end: Date
        let report: BusinessReport
    }

    private struct Activity {
        let date: Date
        let title: String
        let icon: String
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
            VStack(alignment: .leading, spacing: 20) {
                if codes.isEmpty {
                    onboarding
                } else {
                    controls(codes, currency)
                    if let months = try? history(), let month = months.last {
                        dashboard(months, month, currency)
                    } else {
                        ContentUnavailableView("Could not calculate the overview", systemImage: "exclamationmark.triangle",
                                               description: Text("Check the selected period and amounts in Reports."))
                        Button("Open Reports") { navigate(.reports) }
                    }
                }
            }
            .frame(maxWidth: 1080, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .background(.background.secondary)
    }

    private var onboarding: some View {
        let ready = !snapshot.projects.isEmpty
        return VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "chart.bar.xaxis").font(.system(size: 36)).foregroundStyle(.teal)
            Text(ready ? "Create your first invoice" : "Set up your workspace").font(.largeTitle.bold())
            Text(ready ? "Save a draft, then mark it as issued when it should count toward your billed total."
                       : "Add a client and project to start invoicing. You can record business expenses at any time.")
                .foregroundStyle(.secondary)
            HStack {
                Button(ready ? "Open Invoices" : "Open Clients") { navigate(ready ? .invoices : .clients) }
                    .buttonStyle(.borderedProminent)
                Button("Record Expense") { navigate(.expenses) }
            }
            Divider()
            Button("Open Import & Backup") { navigate(.transfers) }
                .buttonStyle(.link)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func controls(_ codes: [String], _ currency: String) -> some View {
        HStack {
            Button("Previous month", systemImage: "chevron.left") { move(-1) }.labelStyle(.iconOnly)
            Text(monthTitle(anchor)).font(.title2.weight(.semibold))
            Button("Next month", systemImage: "chevron.right") { move(1) }.labelStyle(.iconOnly)
            Spacer()
            Button("Today") { anchor = .now }
            Picker("Currency", selection: Binding(get: { currency }, set: { selection = $0 })) {
                ForEach(codes, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func monthTitle(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.wide).year())
    }

    private func move(_ offset: Int) {
        if let date = calendar.date(byAdding: .month, value: offset, to: anchor) { anchor = date }
    }

    private func history() throws -> [Month] {
        let ledger = try snapshot.reconciledLedger()
        let current = try ReportPeriod.month.interval(containing: anchor, in: calendar.timeZone)
        guard let tomorrow = calendar.dateInterval(of: .day, for: .now)?.end
        else { throw LedgerError.invalidDates }
        return try (-5...0).map { index in
            let start = try AccountingCalendar.monthStart(index, from: current.start, in: calendar)
            let end = try AccountingCalendar.monthStart(index + 1, from: current.start, in: calendar)
            let cutoff = start < tomorrow ? min(end, tomorrow) : end
            let report = try ledger.report(DateInterval(start: start, end: cutoff))
            return Month(start: start, end: cutoff, report: report)
        }
    }

    @ViewBuilder
    private func dashboard(_ months: [Month], _ month: Month, _ currency: String) -> some View {
        let totals = month.report.invoiceTotals[currency]
        let cash = month.report.cashActivity[currency]
        let activities = activity(in: currency)
        let recent = activities.filter { $0.date >= month.start && $0.date < month.end }.prefix(5)
        let future = month.start > Date.now
        HStack {
            Text(future ? "Future records" : "Through \(month.end.addingTimeInterval(-1).accountingDate(calendar))")
                .foregroundStyle(.secondary)
            Spacer()
            if recent.isEmpty, let last = activities.first, !calendar.isDate(last.date, equalTo: anchor, toGranularity: .month) {
                Button("View \(monthTitle(last.date))") { anchor = last.date }.buttonStyle(.link)
            }
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
            metric("Billed", "doc.text", totals?.invoiced ?? 0, .invoices)
            metric("Collected", "arrow.down.left", totals?.received ?? 0, .payments)
            metric("Outstanding", "clock", totals?.outstanding ?? 0, .invoices)
            metric("Net bank cash", "building.columns", cash?.net ?? 0, .reports)
        }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                trend(months, currency).frame(minWidth: 460)
                attention(month, currency).frame(minWidth: 260)
            }
            VStack(alignment: .leading, spacing: 16) {
                trend(months, currency)
                attention(month, currency)
            }
        }
        if !recent.isEmpty {
            panel("Recent activity") {
                ForEach(Array(recent.enumerated()), id: \.offset) { _, entry in
                    Button {
                        openRecord(entry.result)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: entry.icon).foregroundStyle(.teal).frame(width: 20)
                            Text(entry.title).lineLimit(1)
                            Spacer()
                            Text(entry.date.accountingDate(calendar)).foregroundStyle(.secondary)
                            Text(entry.money.amount.formatted(.number.precision(.fractionLength(2...38)))).monospacedDigit()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func metric(_ name: String, _ icon: String, _ value: Decimal, _ page: WorkspacePage) -> some View {
        Button { navigate(page) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Label(name, systemImage: icon).foregroundStyle(.secondary)
                Text(value.formatted(.number.precision(.fractionLength(2...38)))).font(.title.weight(.semibold)).monospacedDigit()
                    .lineLimit(2).minimumScaleFactor(0.65).help(value.description)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private func panel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    private func trend(_ months: [Month], _ currency: String) -> some View {
        panel("Cash flow · \(currency)") {
            Chart(months, id: \.start) { month in
                let activity = month.report.cashActivity[currency]
                let label = month.start.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated))
                BarMark(x: .value("Month", label), y: .value("Deposits", activity?.bankDeposits ?? 0))
                    .position(by: .value("Type", "Deposits"))
                    .foregroundStyle(by: .value("Type", "Deposits"))
                BarMark(x: .value("Month", label), y: .value("Expenses", activity?.expenses ?? 0))
                    .position(by: .value("Type", "Expenses"))
                    .foregroundStyle(by: .value("Type", "Expenses"))
            }
            .chartForegroundStyleScale(["Deposits": Color.teal, "Expenses": Color.indigo])
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Monthly cash flow in " + currency)
            .accessibilityValue(months.map { month in
                let cash = month.report.cashActivity[currency]
                return "\(monthTitle(month.start)), deposits \(cash?.bankDeposits ?? 0), expenses \(cash?.expenses ?? 0)"
            }.joined(separator: ". "))
            .frame(height: 165)
        }
    }

    private func attention(_ month: Month, _ currency: String) -> some View {
        panel("Balances · \(currency)") {
            if month.start <= Date.now {
                let today = calendar.startOfDay(for: .now)
                let cutoff = min(month.end, today)
                let paid = snapshot.receipts.filter { $0.receivedAt < month.end }.reduce(into: [UUID: Decimal]()) {
                    $0[$1.invoiceID, default: 0] += $1.gross.amount
                }
                let overdue = snapshot.invoices.count {
                    !$0.isDraft && $0.total.currency == currency && $0.due < cutoff && paid[$0.id, default: 0] < $0.total.amount
                }
                balance("Overdue invoices", String(overdue), .invoices)
            }
            balance("Pending payouts", month.report.pendingPayouts[currency, default: 0].description, .payouts)
            let mrr = month.report.closingMRR[currency, default: 0]
            balance("Monthly recurring", snapshot.retainers.isEmpty ? "Add retainer" : mrr.description, .retainers)
            Divider()
            Button("Open full report") { navigate(.reports) }.buttonStyle(.link)
        }
    }

    private func balance(_ name: String, _ value: String, _ page: WorkspacePage) -> some View {
        Button { navigate(page) } label: {
            HStack {
                Text(name).foregroundStyle(.secondary)
                Spacer()
                Text(value).monospacedDigit().multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func activity(in currency: String) -> [Activity] {
        let names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        var rows = [Activity]()
        for invoice in snapshot.invoices where invoice.total.currency == currency {
            let status = invoice.isDraft ? "Draft" : "Invoice"
            rows.append(Activity(date: invoice.issued, title: "\(status) · \(names[invoice.companyID] ?? "Client")",
                                 icon: "doc.text", money: invoice.total, result: .init(page: .invoices, title: status,
                                    company: invoice.companyID, project: invoice.projectID, invoice: invoice.id)))
        }
        for receipt in snapshot.receipts where receipt.gross.currency == currency {
            rows.append(Activity(date: receipt.receivedAt, title: "Payment · \(receipt.reference.source.platform)",
                                 icon: "arrow.down.left", money: receipt.gross, result: .init(page: .payments, title: receipt.reference.externalID, transaction: receipt.reference)))
        }
        for expense in snapshot.expenses where expense.money.currency == currency {
            rows.append(Activity(date: expense.date, title: expense.memo ?? "Expense", icon: "arrow.up.right",
                                 money: expense.money, result: .init(page: .expenses, title: expense.memo ?? "Expense", expense: expense.id)))
        }
        for payout in snapshot.payouts where payout.bankAmount.currency == currency {
            rows.append(Activity(date: payout.depositedAt, title: "Payout · \(payout.reference.source.platform)",
                                 icon: "building.columns", money: payout.bankAmount, result: .init(page: .payouts, title: payout.reference.externalID, transaction: payout.reference)))
        }
        return rows.sorted { $0.date > $1.date }
    }
}
