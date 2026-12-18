import LedgerCore
import SwiftUI

struct BillingReview: View {
    let snapshot: LedgerSnapshot
    let business: BusinessProfile
    let review: (BillingProposal) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var selected: UUID?
    @State private var months = 1
    @State private var proposals = [BillingProposal]()
    @State private var failed = false

    private var templates: [Invoice] {
        let started = Set(snapshot.invoices.compactMap { $0.billingCycle?.series })
        return snapshot.invoices.filter {
            !$0.isDraft && $0.number != nil && $0.billingCycle == nil && !started.contains($0.id)
        }.sorted { $0.issued > $1.issued }
    }

    private func refresh() {
        do {
            proposals = try snapshot.billingProposals(at: .now, calendar: calendar, business: business,
                                                       repeatFrom: selected, months: months)
            failed = false
        } catch { proposals = []; failed = true }
    }

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Recurring invoices", subtitle: "Review each draft before saving. Nothing is sent automatically.")
            Form {
                Section {
                    Picker("Source", selection: $selected) {
                        Text("Current retainer terms & next invoices").tag(nil as UUID?)
                        ForEach(templates, id: \.id) { invoice in
                            Text("Repeat \(invoice.number ?? "") · \(invoice.total.currency) \(invoice.total.decimalText)")
                                .tag(Optional(invoice.id))
                        }
                    }
                    if selected != nil {
                        Picker("Repeat", selection: $months) {
                            Text("Monthly").tag(1)
                            Text("Quarterly").tag(3)
                            Text("Yearly").tag(12)
                        }.pickerStyle(.segmented)
                    }
                    Text("After you issue a recurring draft, the next period appears here. Check tax, dates and terms before saving.")
                        .foregroundStyle(.secondary)
                }
                Section("Draft proposals") {
                    if failed {
                        Text("Cannot prepare a draft. Check source dates and invoice details.")
                    } else if proposals.isEmpty {
                        Text("No proposals available. Choose an issued invoice above or add a retainer. Check existing drafts before starting another series.")
                    }
                    ForEach(proposals) { proposal in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(proposal.client).font(.headline)
                                Spacer()
                                Text("\(proposal.draft.total.currency) \(proposal.draft.total.decimalText)").monospacedDigit()
                            }
                            Text(proposal.project).foregroundStyle(.secondary)
                            HStack {
                                Text(proposal.cycle.source == .retainer ? "Retainer" : "Recurring invoice")
                                Text(proposal.draft.issued, style: .date)
                                Spacer()
                                Button("Review draft…") { review(proposal) }.buttonStyle(.studioSecondary)
                            }
                            if proposal.possibleDuplicate {
                                Label("Same project and amount already invoiced or drafted this month.", systemImage: "exclamationmark.triangle")
                            }
                        }
                    }
                }
                if snapshot.storageVersion < 6 {
                    Text("Saving a recurring draft uses format 6. Keep a backup for older builds.").foregroundStyle(.secondary)
                }
            }.studioForm()
            HStack { Spacer(); Button("Close") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction) }.studioFooter()
        }.frame(width: 620, height: 520).studioSurface()
        .onAppear(perform: refresh).onChange(of: selected) { refresh() }.onChange(of: months) { refresh() }
    }
}
