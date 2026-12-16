import Foundation

public struct InvoiceDetails: Codable, Sendable, Equatable {
    public let seller: String
    public let billTo: String
    public let terms: String
    public let note: String
    public let logo: Data?
    public let gst: GST?
    public let notes: [GSTNote]?

    public init(seller: String, billTo: String, terms: String, note: String, gst: GST? = nil, notes: [GSTNote]? = nil, logo: Data? = nil) {
        self.logo = logo
        self.gst = gst
        self.notes = notes
        self.seller = seller.trimmingCharacters(in: .whitespacesAndNewlines)
        self.billTo = billTo.trimmingCharacters(in: .whitespacesAndNewlines)
        self.terms = terms.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isComplete: Bool {
        !seller.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func validNumber(_ number: String) -> Bool {
        number.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_\/-]{0,31}/) != nil
    }
}

public enum BillingError: Error, Equatable {
    case invalidNumber, duplicateNumber, incompleteInvoice, missingReason, paymentAttached
    case settledPayment, invalidCorrection, reversedReference, unchanged
}
