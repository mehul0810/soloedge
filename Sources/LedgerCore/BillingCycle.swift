import Foundation

/// One occurrence per source and term. The anchor survives short months and edits.
public struct BillingCycle: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case retainer, invoice }
    public let source: Source
    public let series: UUID
    public let anchor: Date
    public let months: Int
    public let index: Int

    func validate() throws {
        guard anchor.timeIntervalSinceReferenceDate.isFinite, (1...120_000).contains(months),
              (0...(120_000 / months)).contains(index),
              source == .retainer || ([1, 3, 12].contains(months) && index > 0)
        else { throw LedgerError.invalidDates }
    }

    fileprivate var key: String { "\(source.rawValue)-\(series)-\(index)" }
}

public struct BillingProposal: Identifiable, Sendable {
    public let draft: Invoice
    public let cycle: BillingCycle
    public let project: String
    public let client: String
    public let possibleDuplicate: Bool
    public var id: String { cycle.key }
}

extension LedgerSnapshot {
    public var requiresFormat6: Bool {
        invoices.contains(where: \.requiresFormat6) || corrections.contains { change in
            if case .invoice(let item) = change.original, item.requiresFormat6 { return true }
            if case .invoice(let item) = change.replacement, item.requiresFormat6 { return true }
            return false
        }
    }

    func validateCycles() throws {
        var seen = Set<String>()
        for invoice in invoices {
            guard let cycle = invoice.billingCycle else { continue }
            try cycle.validate()
            guard seen.insert(cycle.key).inserted else { throw LedgerStorageError.duplicateRecord }
        }
    }

    /// A proposal is transient. No draft is posted until its edited copy is saved.
    public func billingProposals(at now: Date, calendar: Calendar, business: BusinessProfile,
                                 repeatFrom selected: UUID? = nil, months: Int = 1) throws -> [BillingProposal] {
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let names = Dictionary(uniqueKeysWithValues: companies.map { ($0.id, $0.name) })
        let latest = Dictionary(grouping: invoices.compactMap { $0.billingCycle?.source == .invoice ? $0 : nil },
                                by: { $0.billingCycle?.series })
        let existing = Set(invoices.compactMap { $0.billingCycle?.key })
        let byProject = Dictionary(grouping: invoices, by: \.projectID)
        var proposals = [BillingProposal]()
        func append(_ cycle: BillingCycle, projectID: UUID, total: Money, lines: [InvoiceLine],
                    details: InvoiceDetails, days: Int) throws {
            try cycle.validate()
            guard !existing.contains(cycle.key), let project = projectsByID[projectID],
                  let issued = calendar.date(byAdding: .month, value: cycle.months * cycle.index, to: cycle.anchor),
                  let due = calendar.date(byAdding: .day, value: days, to: issued) else { return }
            let draft = try Invoice(id: UUID(), companyID: project.companyID, projectID: projectID,
                                    total: total, issued: issued, due: due, isDraft: true, lines: lines,
                                    details: details, billingCycle: cycle)
            let duplicate = byProject[projectID]?.contains {
                $0.total == total && calendar.isDate($0.issued, equalTo: issued, toGranularity: .month)
            } == true
            proposals.append(.init(draft: draft, cycle: cycle, project: project.name,
                                   client: names[project.companyID] ?? "", possibleDuplicate: duplicate))
        }
        if selected == nil {
            for term in retainers where term.status(at: now) == .active {
                guard let project = term.projectID, term.monthsPerTerm <= 120_000,
                      let start = calendar.dateInterval(of: .month, for: term.startsAt)?.start,
                      let distance = calendar.dateComponents([.month], from: start, to: now).month else { continue }
                var index = distance / term.monthsPerTerm
                if let date = calendar.date(byAdding: .month, value: index * term.monthsPerTerm, to: term.startsAt),
                   date > now { index = max(0, index - 1) }
                try append(.init(source: .retainer, series: term.id, anchor: term.startsAt,
                                 months: term.monthsPerTerm, index: index),
                           projectID: project, total: term.amountPerTerm,
                           lines: [try InvoiceLine(description: "Retainer · \(term.monthsPerTerm) month term", amount: term.amountPerTerm)],
                           details: InvoiceDetails(seller: business.seller, billTo: "", terms: business.terms,
                                                   note: "", logo: business.logo), days: 30)
            }
        }
        let candidates: [Invoice]
        if let selected {
            candidates = invoices.filter { $0.id == selected && $0.billingCycle == nil && latest[$0.id] == nil }
        } else {
            candidates = latest.values.compactMap { group in
                group.max { ($0.billingCycle?.index ?? 0) < ($1.billingCycle?.index ?? 0) }
            }
        }
        for source in candidates where !source.isDraft {
            guard let info = source.details,
                  let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: source.issued),
                                                      to: calendar.startOfDay(for: source.due)).day else { continue }
            let previous = source.billingCycle
            let cycle = BillingCycle(source: .invoice, series: previous?.series ?? source.id,
                                     anchor: previous?.anchor ?? source.issued, months: previous?.months ?? months,
                                     index: (previous?.index ?? 0) + 1)
            try append(cycle, projectID: source.projectID, total: source.total, lines: source.lines,
                       details: InvoiceDetails(seller: info.seller, billTo: info.billTo, terms: info.terms,
                                               note: info.note, gst: info.gst, logo: info.logo, template: info.template), days: days)
        }
        return proposals.sorted { $0.draft.issued < $1.draft.issued }
    }
}
