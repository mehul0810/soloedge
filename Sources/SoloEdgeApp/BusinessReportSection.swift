import LedgerCore
import SwiftUI

struct BusinessReportSection: View {
    @Environment(\.calendar) private var accounting
    let snapshot: LedgerSnapshot
    @Binding var anchorDate: Date
    @Binding var fiscalMonth: Int
    @State private var period = ReportPeriod.month
    @State private var gstMonth = Date.now
    @State private var page = ReportPage.totals
    @State private var currency = ""
    @State private var summary: BusinessSummaryDocument?
    @State private var notice: String?
    @State private var data: ReportStudioData?
    @State private var failed = false

    private var interval: DateInterval? {
        try? period.interval(containing: anchorDate, in: accounting.timeZone, fiscalYearStartMonth: fiscalMonth)
    }

    private var query: ReportStudioData.Query? {
        interval.map { .init(revision: snapshot.revision, interval: $0, zone: accounting.timeZone,
                             period: period, fiscalMonth: fiscalMonth) }
    }

    private var current: ReportStudioData? { data?.query == query ? data : nil }
    private var codes: [String] { current?.currencies ?? [] }
    private var code: String { codes.contains(currency) ? currency : codes.first ?? "" }

    private var periodLabel: String {
        guard let interval else { return "Choose a period" }
        if period == .month {
            return interval.start.formatted(Date.FormatStyle(calendar: accounting, timeZone: accounting.timeZone)
                .month(.wide).year())
        }
        return ReportStudioData.label(interval, in: accounting)
    }

    private func move(_ direction: Int) {
        guard let interval else { return }
        anchorDate = direction < 0 ? interval.start.addingTimeInterval(-1) : interval.end
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudioHeader(title: "Reports", subtitle: page == .gst ? "GST worksheets" : periodLabel) {
                if page != .gst {
                    Picker("Reporting period", selection: $period) {
                        Text("Month").tag(ReportPeriod.month)
                        Text("Quarter").tag(ReportPeriod.quarter)
                        Text("Year").tag(ReportPeriod.year)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.large)
                    if page == .totals {
                        if !codes.isEmpty {
                            Picker("Currency", selection: Binding(get: { code }, set: { currency = $0 })) {
                                ForEach(codes, id: \.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width: 82).controlSize(.large)
                        }
                    }
                    Button("Preview Summary", action: prepareSummary).buttonStyle(.studioPrimary)
                        .help("Preview shareable summary for all currencies")
                }
            }.padding(.horizontal, -22)
            ViewThatFits(in: .horizontal) {
                HStack { pages; Spacer(); dateControls }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) { pages; dateControls }
            }
            if let notice { Text(notice).foregroundStyle(.secondary).textSelection(.enabled) }
            if page == .gst {
                Form { GSTReportSection(snapshot: snapshot, month: $gstMonth) }
                    .studioForm()
            } else if let query {
                if page == .totals {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let current {
                                if code.isEmpty {
                                    ContentUnavailableView("No activity for this period", systemImage: "chart.bar")
                                } else {
                                    ReportStudio(data: current, code: code, hasRetainers: !snapshot.retainers.isEmpty)
                                }
                            } else if failed {
                                Text("This report couldn’t be calculated. Check the dates and amounts.")
                            } else {
                                ProgressView("Calculating report…")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Form {
                        ReportBreakdown(page: page, snapshot: snapshot, period: period, anchor: anchorDate,
                                        yearStart: fiscalMonth, currency: $currency)
                            .id(query)
                    }
                    .studioForm()
                }
            } else { Text("Choose a valid reporting period.") }
        }
        .padding(.horizontal, 22).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $summary) { BusinessSummaryPreview(summary: $0) }
        .task(id: query) {
            failed = false
            notice = nil
            guard let query else { return }
            let work = Task.detached(priority: .userInitiated) { [snapshot] in
                try ReportStudioData(snapshot: snapshot, query: query)
            }
            do {
                let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                if !Task.isCancelled { data = value }
            } catch { if !Task.isCancelled { failed = true; data = nil } }
        }
    }

    private var pages: some View {
        Picker("Report", selection: $page) {
            ForEach(ReportPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    @ViewBuilder private var dateControls: some View {
        if page != .gst {
            HStack(spacing: 8) {
                if period != .month {
                    Picker("Financial year", selection: $fiscalMonth) {
                        Text("April to March").tag(4)
                        Text("January to December").tag(1)
                    }.labelsHidden().fixedSize()
                }
                Button("Previous period", systemImage: "chevron.left") { move(-1) }.buttonStyle(.studioIcon).labelStyle(.iconOnly)
                DatePicker("Date in period", selection: $anchorDate, displayedComponents: .date).labelsHidden()
                Button("Next period", systemImage: "chevron.right") { move(1) }.buttonStyle(.studioIcon).labelStyle(.iconOnly)
                Button("Today") { anchorDate = .now }.buttonStyle(.studioSecondary)
            }.fixedSize()
        }
    }

    private func prepareSummary() {
        do {
            let data = try ShareableBusinessSummary.json(from: snapshot, period: period,
                                                         containing: anchorDate, timeZone: accounting.timeZone,
                                                         fiscalYearStartMonth: fiscalMonth)
            summary = BusinessSummaryDocument(data: data)
            notice = nil
        } catch { notice = "Couldn’t generate a shareable summary. The ledger was unchanged." }
    }
}
