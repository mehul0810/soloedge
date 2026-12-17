import Foundation
import LedgerCore
import Testing

@Test func accountingChoicesIncludeExactActiveIdentifierOnce() throws {
    let india = try #require(TimeZone(identifier: "Asia/Kolkata"))
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let offset = try #require(TimeZone(secondsFromGMT: 19_800))
    for zone in [india, london, offset, .gmt] {
        let choices = AccountingCalendar.timeZoneChoices(including: zone)
        #expect(choices.filter { $0 == zone.identifier }.count == 1)
        #expect(Set(choices) == Set(TimeZone.knownTimeZoneIdentifiers).union([zone.identifier]))
    }
}
