import Foundation

public enum StatementDateFormat: String, CaseIterable, Sendable {
    case ymd = "YYYY-MM-DD"
    case dmy = "DD/MM/YYYY"
    case mdy = "MM/DD/YYYY"
    case timestamp = "YYYY-MM-DD HH:mm:ss"
    case iso8601 = "ISO 8601 with time zone"

    fileprivate func parse(_ text: String, zone: TimeZone) -> Date? {
        switch self {
        case .ymd:
            return PaymentCSV.localDate(text, timeZone: zone)
        case .dmy, .mdy:
            guard let match = text.wholeMatch(of: /([0-9]{2})\/([0-9]{2})\/([0-9]{4})/) else { return nil }
            let month = self == .dmy ? match.2 : match.1
            let day = self == .dmy ? match.1 : match.2
            return PaymentCSV.localDate("\(match.3)-\(month)-\(day)", timeZone: zone)
        case .timestamp:
            guard let match = text.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})/),
                  let date = PaymentCSV.localDate(String(match.1), timeZone: zone),
                  let hour = Int(match.2), let minute = Int(match.3), let second = Int(match.4),
                  hour < 24, minute < 60, second < 60 else { return nil }
            let calendar = AccountingCalendar.calendar(in: zone)
            // Neither shift a nonexistent local time nor guess which repeated hour was intended.
            guard let instant = calendar.date(bySettingHour: hour, minute: minute, second: second, of: date,
                                               matchingPolicy: .strict, repeatedTimePolicy: .first),
                  calendar.isDate(instant, inSameDayAs: date),
                  instant == calendar.date(bySettingHour: hour, minute: minute, second: second, of: date,
                                           matchingPolicy: .strict, repeatedTimePolicy: .last) else { return nil }
            return instant
        case .iso8601:
            guard text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])/) != nil,
                  PaymentCSV.localDate(String(text.prefix(10)), timeZone: .gmt) != nil else { return nil }
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
        }
    }
}

/// Column offsets are zero-based. Use the fixed currency only when no currency column is mapped.
public struct StatementMapping: Sendable, Equatable {
    public var reference: Int?
    public var gross: Int?
    public var fee: Int?
    public var currency: Int?
    public var received: Int?
    public var status: Int?
    public var currencyCode = ""
    public var includedStatuses: Set<String> = []
    public var negativeFees = false
    public var allowBlankFees = false
    public var dateFormat = StatementDateFormat.ymd

    public init() {}
}

public enum StatementMappingError: LocalizedError, Equatable {
    case file(String)
    case mapping(String)
    case record(Int, String)

    public var errorDescription: String? {
        switch self {
        case .file(let reason), .mapping(let reason): reason
        case let .record(number, reason): "Record \(number) · \(reason)"
        }
    }
}

/// An in-memory preview. Only an explicitly excluded status can omit a record.
public struct MappedStatement: Sendable {
    public let headers: [String]
    private let rows: ArraySlice<[String]>
    public var rowCount: Int { rows.count }

    public init(_ data: Data) throws {
        guard data.count <= PaymentCSV.maxBytes else { throw StatementMappingError.file("Choose a CSV file up to 1 MiB.") }
        guard var text = String(data: data, encoding: .utf8) else {
            throw StatementMappingError.file("Save the CSV as UTF-8 and try again.")
        }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let records: [[String]]
        do { records = try PaymentCSV.records(in: text) }
        catch PaymentCSVError.tooManyRows { throw StatementMappingError.file("Choose a CSV with at most 1,000 data records.") }
        catch { throw StatementMappingError.file("Check the CSV quoting and remove line breaks inside fields.") }
        guard let first = records.first, records.count > 1 else {
            throw StatementMappingError.file("Include a header and at least one payment record.")
        }
        guard first.count <= 128, first.allSatisfy({ $0.utf8.count <= 128 }) else {
            throw StatementMappingError.file("Reduce the CSV to 128 columns or fewer and limit each header to 128 UTF-8 bytes.")
        }
        let labels = first.map { $0.trimmingCharacters(in: .whitespaces) }
        guard labels.allSatisfy({ !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              Set(labels.map { $0.lowercased() }).count == labels.count else {
            throw StatementMappingError.file("Give each column a unique, nonempty header.")
        }
        for (index, row) in records.dropFirst().enumerated() where row.count != labels.count {
            throw StatementMappingError.record(index + 2, "Expected \(labels.count) columns. Check commas and quoting.")
        }
        headers = labels
        rows = records.dropFirst()
    }

    /// An empty result means the column cannot be used as a status filter.
    /// Never truncate labels or return a partial list of options.
    public func values(in column: Int) -> [String] {
        guard headers.indices.contains(column) else { return [] }
        var options = Set<String>()
        for row in rows {
            let value = row[column].trimmingCharacters(in: .whitespaces)
            guard value.utf8.count <= 96, value.rangeOfCharacter(from: .controlCharacters) == nil else { return [] }
            options.insert(value)
            guard options.count <= 64 else { return [] }
        }
        return options.sorted()
    }

    public var suggested: StatementMapping {
        let names = headers.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        func column(_ candidates: Set<String>) -> Int? {
            let matches = names.indices.filter { candidates.contains(names[$0]) }
            return matches.count == 1 ? matches.first : nil
        }
        var result = StatementMapping()
        result.reference = column(["reference", "transactionid", "paymentid", "chargetransactionid"])
        result.gross = column(["gross", "grossamount", "amount", "ordertotal", "total", "paymentamount"])
        result.fee = column(["fee", "fees", "paymentfee", "processingfee", "transactionfee"])
        result.currency = column(["currency", "currencycode", "ordercurrency", "paymentcurrency"])
        result.received = column(["receivedon", "receivedat", "date", "datepaid", "paiddate", "paidat", "paymentdate", "transactiondate"])
        result.status = column(["status", "paymentstatus", "orderstatus", "transactionstatus"])
        return result
    }

    public func batch(mapping: StatementMapping, provider: PaymentProvider, account: String, zone: TimeZone) throws -> ProviderBatch {
        guard ProviderSettings.valid(account) else { throw StatementMappingError.mapping("Enter a valid local account label.") }
        guard let reference = mapping.reference, let gross = mapping.gross, let received = mapping.received else {
            throw StatementMappingError.mapping("Choose the payment reference, gross amount and received date columns.")
        }
        let offsets = [reference, gross, received] + [mapping.currency, mapping.fee, mapping.status].compactMap { $0 }
        guard Set(offsets).count == offsets.count, offsets.allSatisfy(headers.indices.contains) else {
            throw StatementMappingError.mapping("Use a different CSV column for each field.")
        }
        guard mapping.currency != nil || !mapping.currencyCode.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw StatementMappingError.mapping("Choose a currency column or enter a fixed currency code.")
        }
        if let status = mapping.status {
            let options = values(in: status)
            guard !options.isEmpty else {
                throw StatementMappingError.mapping("Choose a status column with up to 64 distinct labels, each up to 96 UTF-8 bytes without control characters.")
            }
            guard !mapping.includedStatuses.isEmpty, mapping.includedStatuses.isSubset(of: Set(options)) else {
                throw StatementMappingError.mapping("Choose the statuses that represent received payments.")
            }
        } else if !mapping.includedStatuses.isEmpty {
            throw StatementMappingError.mapping("Choose the status column again or clear the status filter.")
        }

        var payments: [ProviderPayment] = []
        var references: [String: (included: Bool, record: Int)] = [:]
        var skipped = 0
        for (index, row) in rows.enumerated() {
            func invalid(_ reason: String) -> StatementMappingError { .record(index + 2, reason) }
            if let status = mapping.status {
                let value = row[status].trimmingCharacters(in: .whitespaces)
                guard !value.isEmpty else { throw invalid("Missing payment status.") }
                let included = mapping.includedStatuses.contains(value)
                let id = row[reference].trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty {
                    if let earlier = references[id], earlier.included != included {
                        throw invalid("Record \(earlier.record) shares this payment reference but the status filter excludes one of them. Resolve pending, paid or refunded entries in the source file before importing.")
                    }
                    references[id] = (included, index + 2)
                }
                guard included else { skipped += 1; continue }
            }
            let currency = mapping.currency.map { row[$0] } ?? mapping.currencyCode
            guard let amount = try? Money(exactText: row[gross], currency: currency) else {
                throw invalid("Check the currency code and use a positive gross amount without grouping separators.")
            }
            guard let date = mapping.dateFormat.parse(row[received].trimmingCharacters(in: .whitespaces), zone: zone) else {
                throw invalid("Check the received date and time. Expected \(mapping.dateFormat.rawValue).")
            }
            var fee: Money?
            if let column = mapping.fee {
                let text = row[column].trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty || mapping.allowBlankFees else {
                    throw invalid("The fee is blank. Enter the actual fee or confirm that blank fees mean zero.")
                }
                if !text.isEmpty && text.wholeMatch(of: /-?0+(\.0+)?/) == nil {
                    let magnitude = mapping.negativeFees ? String(text.dropFirst()) : text
                    guard text.hasPrefix("-") == mapping.negativeFees, magnitude.first?.isNumber == true,
                          let charge = try? Money(exactText: magnitude, currency: currency),
                          charge.amount <= amount.amount, (try? amount.amount.subtractingExactly(charge.amount)) != nil else {
                        throw invalid("Check the fee sign and amount. A fee cannot exceed the gross payment.")
                    }
                    fee = charge
                }
            }
            guard let payment = try? ProviderPayment(reference: row[reference], gross: amount, fee: fee, received: date) else {
                throw invalid("Use a nonempty payment reference up to 160 bytes with no outer spaces or control characters.")
            }
            payments.append(payment)
        }
        return ProviderBatch(provider: provider, account: account, payments: payments, skipped: skipped)
    }
}
