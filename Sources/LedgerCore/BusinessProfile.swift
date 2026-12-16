import Darwin
import Foundation

public enum BusinessProfileError: Error, LocalizedError {
    case logo, identity, taxID, series, currency, changed, invalid
    public var errorDescription: String? {
        switch self {
        case .logo: "Choose a PNG or JPEG up to 4 MiB and 20 megapixels."
        case .identity: "Enter a business name. Keep names under 200 characters and addresses and terms under 2,000."
        case .taxID: "Check the GSTIN, PAN and six-digit service code. Leave unused fields empty."
        case .series: "Use 1–8 letters or digits for the invoice series."
        case .currency: "Enter a three-letter currency code."
        case .changed: "Business settings changed elsewhere. Reopen this profile before saving."
        case .invalid: "Business settings couldn’t be verified. Check the profile folder or restore a backup."
        }
    }
}

/// Optional per-profile defaults. Issued documents use frozen invoice fields.
public struct BusinessProfile: Codable, Equatable, Sendable {
    public var logo: Data?
    public var name = ""
    public var address = ""
    public var gstin = ""
    public var pan = ""
    public var sac = ""
    public var lut = ""
    public var series = "INV"
    public var currency = "INR"
    public var terms = ""
    public var seller: String { [name, address].filter { !$0.isEmpty }.joined(separator: "\n") }

    public init() {}

    public func normalized() throws -> Self {
        if let logo { _ = try InvoiceLogo.image(logo) }
        var copy = self
        for key in [\Self.name, \.address, \.terms, \.lut, \.gstin, \.pan, \.sac, \.series, \.currency] {
            copy[keyPath: key] = self[keyPath: key].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        copy.currency = copy.currency.uppercased()
        copy.gstin = copy.gstin.uppercased()
        copy.pan = copy.pan.uppercased()
        copy.series = copy.series.uppercased()
        guard !copy.name.isEmpty, copy.name.count < 200, copy.terms.count < 2000, copy.address.count < 2000,
              copy.lut.count <= 120 else { throw BusinessProfileError.identity }
        guard (try? Money(1, copy.currency)) != nil else { throw BusinessProfileError.currency }
        guard copy.series.wholeMatch(of: /[A-Z0-9]{1,8}/) != nil else { throw BusinessProfileError.series }
        guard copy.gstin.isEmpty || GST().gstin(copy.gstin),
              copy.pan.isEmpty || copy.pan.wholeMatch(of: /[A-Z]{5}[0-9]{4}[A-Z]/) != nil,
              copy.sac.isEmpty || copy.sac.wholeMatch(of: /99[0-9]{4}/) != nil,
              copy.gstin.isEmpty || copy.pan.isEmpty || copy.gstin.dropFirst(2).prefix(10) == copy.pan
        else { throw BusinessProfileError.taxID }
        return copy
    }

    public func nextNumber(in snapshot: LedgerSnapshot) -> String {
        if series == "INV" { return snapshot.nextInvoiceNumber }
        let prefix = series + "-"
        var maxIndex = 0
        func count(_ number: String) {
            let n = number.uppercased()
            guard n.hasPrefix(prefix),
                  n.count <= 16, let index = Int(n.dropFirst(prefix.count)) else { return }
            maxIndex = max(maxIndex, index)
        }
        func include(_ invoice: Invoice) {
            if let n = invoice.number { count(n) }
            invoice.gstNotes.forEach { count($0.number) }
        }
        snapshot.invoices.forEach(include)
        for correction in snapshot.corrections {
            if case .invoice(let invoice) = correction.original { include(invoice) }
        }
        let number = prefix + String(format: "%04ld", maxIndex + 1)
        return number.count <= 16 ? number : ""
    }

    public static func validate(_ data: Data) throws {
        _ = try decode(data)
    }

    private static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65536 else { throw BusinessProfileError.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard try value.normalized() == value else { throw BusinessProfileError.invalid }
        return value
    }

    public static func load(in directory: URL) throws -> Self {
        let url = directory.appendingPathComponent("business.json")
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return Self() }
            throw BusinessProfileError.invalid
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_size <= 65536, let data = try handle.read(upToCount: 65537),
              data.count == info.st_size else { throw BusinessProfileError.invalid }
        return try decode(data)
    }

    @discardableResult
    public func save(in directory: URL, replacing prior: Self) throws -> Self {
        let value = try normalized()
        let data = try JSONEncoder().encode(value)
        try Self.validate(data)
        let dir = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw BusinessProfileError.invalid }
        defer { Darwin.close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
              flock(dir, LOCK_EX | LOCK_NB) == 0, try Self.load(in: directory) == prior
        else { throw BusinessProfileError.changed }
        let temp = ".business-" + UUID().uuidString
        let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw BusinessProfileError.invalid }
        defer { unlinkat(dir, temp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard renameat(dir, temp, dir, "business.json") == 0 else { throw BusinessProfileError.invalid }
        return value
    }
}
