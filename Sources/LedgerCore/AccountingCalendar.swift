import Foundation

/// Calendar dates are interpreted in the same zone for entry, import and reporting.
/// The local preference is independent of the ledger and never rewrites legacy dates.
public enum AccountingCalendar {
    private static let key = "SoloEdge.accountingTimeZone"

    public static func resolve(in defaults: UserDefaults, initial: TimeZone) throws -> TimeZone {
        if let identifier = defaults.string(forKey: key) {
            guard let zone = TimeZone(identifier: identifier) else { throw LedgerError.invalidDates }
            return zone
        }
        defaults.set(initial.identifier, forKey: key)
        return initial
    }

    public static func select(_ zone: TimeZone, in defaults: UserDefaults) {
        defaults.set(zone.identifier, forKey: key)
    }

    /// Foundation can resolve Asia/Kolkata while listing only Asia/Calcutta.
    /// Preserve the exact active identifier so viewing Settings never changes it.
    package static func timeZoneChoices(including zone: TimeZone) -> [String] {
        let known = TimeZone.knownTimeZoneIdentifiers
        return known.contains(zone.identifier) ? known : [zone.identifier] + known
    }

    /// A midnight transition can move day one to 01:00. Never carry that hour into another month.
    public static func monthStart(_ offset: Int, from date: Date, in calendar: Calendar) throws -> Date {
        guard let shifted = calendar.date(byAdding: .month, value: offset, to: date),
              let start = calendar.dateInterval(of: .month, for: shifted)?.start else { throw LedgerError.invalidDates }
        return start
    }

    public static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
}
