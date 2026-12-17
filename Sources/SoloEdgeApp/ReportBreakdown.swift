import Charts
import LedgerCore
import SwiftUI

enum ReportPage: String, CaseIterable {
    case totals = "Summary", aging = "Overdue aging", clients = "Clients", trends = "Monthly cash flow", gst = "GST"
}

struct ReportBreakdown: View {
    let page: ReportPage
    let snapshot: LedgerSnapshot
    let period: ReportPeriod
    let anchor: Date
    let yearStart: Int
    @Environment(\.calendar) private var calendar
    @Binding var currency: String
    @State private var result: [String: ReportInsights]?
    @State private var failed = false
    @State private var filter = ""
    @State private var limit = 25

    var body: some View {
        Group {
            if let result {
                let codes = result.keys.sorted()
                let code = codes.contains(currency) ? currency : codes.first ?? ""
                if let row = result[code] {
                    Section {
                        Picker("Currency", selection: Binding(get: { code }, set: { currency = $0 })) {
                            ForEach(codes, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    switch page {
                    case .aging: aging(row)
                    case .clients: clients(row)
                    case .trends: trends(row)
                    case .totals, .gst: EmptyView()
                    }
                } else {
                    Text("No invoice balances or activity in the last 12 months of this report.").foregroundStyle(.secondary)
                }
            } else if failed {
                Text("Could not calculate the breakdown exactly. Check the dates and amounts.")
            } else {
                ProgressView("Calculating breakdown…")
            }
        }
        .task {
            guard result == nil, !failed else { return }
            let zone = calendar.timeZone
            let work = Task.detached(priority: .userInitiated) { [snapshot, period, anchor, yearStart] in
                try snapshot.insights(period: period, containing: anchor, timeZone: zone, fiscalYearStartMonth: yearStart)
            }
            do {
                result = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
            } catch { failed = !Task.isCancelled }
        }
    }

    @ViewBuilder private func aging(_ row: ReportInsights) -> some View {
        Section("Unpaid invoices past due at close") {
            if row.overdue.isEmpty {
                Text("No overdue balances in this currency.")
            } else {
                Text("An invoice due on the last day counts as one day overdue at close.")
                    .foregroundStyle(.secondary)
                ForEach(AgeBand.allCases, id: \.self) { band in
                    if let items = row.overdue[band] {
                        DisclosureGroup {
                            ForEach(items.prefix(limit)) { item in
                                LabeledContent {
                                    Text(item.amount.displayAmount).monospacedDigit()
                                } label: {
                                    Text(item.client + " · " + item.number).textSelection(.enabled)
                                    Text("Due \(item.due.accountingDate(calendar)) · \(item.days) \(item.days == 1 ? "day" : "days") overdue")
                                }
                            }
                            more(items.count)
                        } label: {
                            LabeledContent("\(band.rawValue) · \(items.count) \(items.count == 1 ? "invoice" : "invoices")",
                                           value: row.balances[band, default: 0].displayAmount)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func clients(_ row: ReportInsights) -> some View {
        let matches = row.clients.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        Section("Client revenue") {
            Text("Billed and collected cover the selected period. Collections include fees withheld. Open balances include earlier invoices.")
                .foregroundStyle(.secondary)
            TextField("Find a client", text: $filter)
            if matches.isEmpty {
                Text("No matching client activity.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 10) {
                    GridRow {
                        Text("Client").gridColumnAlignment(.leading)
                        Text("Billed")
                        Text("Collected")
                        Text("Open at close")
                    }.font(.headline)
                    ForEach(matches.prefix(limit)) { client in
                        GridRow {
                            Text(client.name).frame(maxWidth: .infinity, alignment: .leading)
                            Text(client.billed.displayAmount)
                            Text(client.collected.displayAmount)
                            Text(client.outstanding.displayAmount)
                        }
                    }
                }.monospacedDigit().textSelection(.enabled)
                more(matches.count)
            }
        }
    }

    @ViewBuilder private func more(_ count: Int) -> some View {
        if count > limit {
            Button("Show more (\(count - limit) remaining)") { limit += 25 }.buttonStyle(.studioLink)
        }
    }

    private func title(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).year())
    }

    @ViewBuilder private func trends(_ row: ReportInsights) -> some View {
        Section("Net bank cash · 12 months through period close") {
            Chart {
                ForEach(row.months) { flow in
                    BarMark(x: .value("Month", title(flow.id)), y: .value("Net cash", flow.net))
                        .foregroundStyle(flow.net < 0 ? Color.orange : Color(red: 0.10, green: 0.32, blue: 0.91))
                        .accessibilityLabel(title(flow.id))
                        .accessibilityValue(flow.net.displayAmount)
                }
                RuleMark(y: .value("Zero", 0)).foregroundStyle(.secondary)
            }
            .chartXAxis { AxisMarks(values: row.months.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? title($0.element.id) : nil }) }
            .frame(height: 160)
            Text("Each row covers a full month. Net cash equals bank deposits less expenses.")
                .foregroundStyle(.secondary)
            ScrollView(.horizontal) {
                Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 10) {
                    GridRow {
                        Text("Month").gridColumnAlignment(.leading)
                        Text("Billed")
                        Text("Collected")
                        Text("Deposits")
                        Text("Expenses")
                        Text("Net cash")
                    }.font(.headline)
                    ForEach(row.months.reversed()) { flow in
                        GridRow {
                            Text(title(flow.id))
                            Text(flow.billed.displayAmount)
                            Text(flow.collected.displayAmount)
                            Text(flow.deposits.displayAmount)
                            Text(flow.expenses.displayAmount)
                            Text(flow.net.displayAmount)
                        }
                    }
                }.monospacedDigit().textSelection(.enabled).padding(.bottom, 6)
            }
        }
    }
}
