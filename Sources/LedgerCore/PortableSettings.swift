import Foundation

/// Explicit allowlist. Credentials, file bookmarks, paths, and backup destinations never travel.
public struct PortableSettings: Codable, Equatable, Sendable {
    public var zone: String
    public var fiscalMonth: Int
    public var invoiceStatus: String
    public var invoiceSort: String
    public var ascending: Bool
    public var columns: Data?

    public init(zone: String, fiscalMonth: Int, invoiceStatus: String = "All",
                invoiceSort: String = "date", ascending: Bool = false, columns: Data? = nil) {
        self.zone = zone
        self.fiscalMonth = fiscalMonth
        self.invoiceStatus = invoiceStatus
        self.invoiceSort = invoiceSort
        self.ascending = ascending
        self.columns = columns
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        _ = try Self.decode(bytes)
        return bytes
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 256 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard TimeZone(identifier: value.zone) != nil, [1, 4].contains(value.fiscalMonth),
              ["All", "Draft", "Open", "Overdue", "Paid"].contains(value.invoiceStatus),
              ["date", "due", "number", "client", "status"].contains(value.invoiceSort) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }
}
