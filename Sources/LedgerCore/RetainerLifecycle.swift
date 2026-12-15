import Foundation

public enum RetainerChange: Sendable {
    case end(Retainer, firstInactive: Date)
    case renew(Retainer, effective: Date, amount: Money, months: Int, firstInactive: Date?)
}

public enum RetainerChangeError: Error, Equatable {
    case invalidBoundary, overlappingTerm
}

public extension Retainer {
    enum Status: String, Sendable {
        case scheduled = "Scheduled"
        case active = "Active"
        case ended = "Ended"
    }

    func status(at instant: Date) -> Status {
        if instant < startsAt { return .scheduled }
        if let endsAt, instant >= endsAt { return .ended }
        return .active
    }

    /// Calculate each anniversary from the original start. A February clamp
    /// must not move a January 31 monthly retainer to March 28.
    func nextTermDate(onOrAfter instant: Date, calendar: Calendar) -> Date? {
        guard let startMonth = calendar.dateInterval(of: .month, for: startsAt)?.start,
              let queryMonth = calendar.dateInterval(of: .month, for: instant)?.start,
              let distance = calendar.dateComponents([.month], from: startMonth, to: queryMonth).month
        else { return nil }
        let offset = max(monthsPerTerm, (distance / monthsPerTerm) * monthsPerTerm)
        guard offset <= 120_000, var date = calendar.date(byAdding: .month, value: offset, to: startsAt) else {
            return nil
        }
        if date < instant {
            guard let next = calendar.date(byAdding: .month, value: offset + monthsPerTerm, to: startsAt) else {
                return nil
            }
            date = next
        }
        if let endsAt, date >= endsAt { return nil }
        return date
    }
}

public extension InvoiceWorkspace {
    /// End the previous rate and begin the next in a single revision. A fixed
    /// term already has its boundary and remains unchanged when renewed.
    mutating func applyRetainerChange(_ change: RetainerChange) throws {
        switch change {
        case let .end(original, firstInactive):
            guard firstInactive > original.startsAt,
                  original.endsAt.map({ firstInactive < $0 }) ?? true else {
                throw RetainerChangeError.invalidBoundary
            }
            let ended = try original.ending(at: firstInactive)
            try correct(.retainer(original), replacingWith: .retainer(ended), reason: "Retainer terminated")
        case let .renew(original, effective, amount, months, end):
            var terms = snapshot.retainers
            guard let index = terms.firstIndex(of: original), let project = original.projectID else {
                throw BillingError.invalidCorrection
            }
            guard effective > original.startsAt, original.endsAt.map({ $0 == effective }) ?? true,
                  end.map({ $0 > effective }) ?? true else { throw RetainerChangeError.invalidBoundary }
            let next = try Retainer(id: UUID(), amountPerTerm: amount, monthsPerTerm: months,
                                    startsAt: effective, endsAt: end, projectID: project)
            guard !terms.contains(where: { other in
                other.id != original.id && other.projectID == project &&
                (other.amountPerTerm.currency == amount.currency || other.startsAt == effective) &&
                (other.endsAt.map { effective < $0 } ?? true) && (end.map { other.startsAt < $0 } ?? true)
            }) else { throw RetainerChangeError.overlappingTerm }
            var history = snapshot.corrections
            if original.endsAt == nil {
                let ended = try original.ending(at: effective)
                terms[index] = ended
                history.append(Correction(id: UUID(), original: .retainer(original), replacement: .retainer(ended),
                                          reason: "Retainer renewed · successor " + next.id.uuidString, date: .now))
            }
            terms.append(next)
            try save(companies: snapshot.companies, projects: snapshot.projects, invoices: snapshot.invoices,
                     retainers: terms, corrections: history)
        }
    }
}

private extension Retainer {
    func ending(at date: Date) throws -> Retainer {
        try Retainer(id: id, amountPerTerm: amountPerTerm, monthsPerTerm: monthsPerTerm,
                     startsAt: startsAt, endsAt: date, projectID: projectID)
    }
}
