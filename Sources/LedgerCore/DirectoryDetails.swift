import Foundation

private func clean(_ text: String?) -> String? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}

private func defaultsIssue(currency: String?, rate: String?, days: Int?) -> String? {
    if let currency, (try? Money(1, currency)) == nil { return "Enter a valid currency code, such as USD." }
    if let rate, (try? Money(exactText: rate, currency: currency ?? "")) == nil {
        return "Enter a positive hourly rate and its currency."
    }
    if let days, !(0...3650).contains(days) { return "Use 0 to 3650 days for the payment period." }
    return nil
}

public struct ClientDetails: Codable, Equatable, Sendable {
    public let contactName: String
    public let email: String
    public let phone: String
    public let billingAddress: String
    public let currency: String?
    public let hourlyRate: String?
    public let dueDays: Int?
    public let gstin: String?
    public let country: String?
    public let classification: String?
    public let terms: String?
    public let archived: Bool?

    public init(contactName: String = "", email: String = "", phone: String = "", billingAddress: String = "",
                currency: String? = nil, hourlyRate: String? = nil, dueDays: Int? = nil, gstin: String? = nil,
                country: String? = nil, classification: String? = nil, terms: String? = nil,
                archived: Bool? = nil) {
        self.contactName = contactName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        self.phone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        self.billingAddress = billingAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currency = clean(currency)?.uppercased()
        self.hourlyRate = clean(hourlyRate)
        self.dueDays = dueDays
        self.gstin = clean(gstin)?.uppercased()
        self.country = clean(country)
        self.classification = clean(classification)
        self.terms = clean(terms)
        self.archived = archived == true ? true : nil
    }

    var normalized: Self? {
        let value = Self(contactName: contactName, email: email, phone: phone, billingAddress: billingAddress,
                         currency: currency, hourlyRate: hourlyRate, dueDays: dueDays, gstin: gstin, country: country,
                         classification: classification, terms: terms, archived: archived)
        return value == Self() ? nil : value
    }

    public var needsFormat8: Bool {
        currency != nil || hourlyRate != nil || dueDays != nil || gstin != nil || country != nil ||
        classification != nil || terms != nil || archived != nil
    }

    public var validationIssue: String? {
        if let issue = defaultsIssue(currency: currency, rate: hourlyRate, days: dueDays) { return issue }
        if let gstin, !GST().gstin(gstin) { return "Check the client GSTIN." }
        if let classification, !["Individual", "Company"].contains(classification) { return "Choose a client type." }
        return nil
    }
}

public struct ProjectDetails: Codable, Equatable, Sendable {
    public let scope: String
    public let reference: String
    public let notes: String
    public let currency: String?
    public let hourlyRate: String?
    public let dueDays: Int?
    public let status: String?
    public let billingType: String?
    public let budget: String?
    public let startDate: Date?
    public let endDate: Date?

    public init(scope: String = "", reference: String = "", notes: String = "", currency: String? = nil,
                hourlyRate: String? = nil, dueDays: Int? = nil, status: String? = nil,
                billingType: String? = nil, budget: String? = nil, startDate: Date? = nil,
                endDate: Date? = nil) {
        self.scope = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        self.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currency = clean(currency)?.uppercased()
        self.hourlyRate = clean(hourlyRate)
        self.dueDays = dueDays
        self.status = clean(status)
        self.billingType = clean(billingType)
        self.budget = clean(budget)
        self.startDate = startDate
        self.endDate = endDate
    }

    var normalized: Self? {
        let value = Self(scope: scope, reference: reference, notes: notes, currency: currency, hourlyRate: hourlyRate,
                         dueDays: dueDays, status: status, billingType: billingType, budget: budget,
                         startDate: startDate, endDate: endDate)
        return value == Self() ? nil : value
    }

    public var needsFormat8: Bool {
        currency != nil || hourlyRate != nil || dueDays != nil || status != nil || billingType != nil ||
        budget != nil || startDate != nil || endDate != nil
    }

    public var validationIssue: String? {
        if let issue = defaultsIssue(currency: currency, rate: hourlyRate, days: dueDays) { return issue }
        if let budget, (try? Money(exactText: budget, currency: currency ?? "")) == nil {
            return "Enter a positive budget and its currency."
        }
        if let startDate, let endDate, startDate > endDate { return "End date must follow the start date." }
        if let billingType, !["Hourly", "Fixed price", "Retainer"].contains(billingType) { return "Choose a billing type." }
        if let status, !["Planned", "Active", "Paused", "Completed"].contains(status) { return "Choose a project status." }
        return nil
    }
}

extension LedgerSnapshot {
    public var requiresDirectoryFormat8: Bool {
        companies.contains { $0.details?.needsFormat8 == true } || projects.contains { $0.details?.needsFormat8 == true }
    }

    public var requiresFormat7: Bool {
        companies.contains { $0.details != nil } || projects.contains { $0.details != nil }
    }
}

extension InvoiceWorkspace {
    public mutating func updateCompanyDetails(id: UUID, details: ClientDetails?) throws {
        var companies = snapshot.companies
        guard let index = companies.firstIndex(where: { $0.id == id }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        companies[index] = try ClientCompany(id: id, name: companies[index].name, details: details)
        try save(companies: companies, projects: snapshot.projects, invoices: snapshot.invoices)
    }

    public mutating func updateProjectDetails(id: UUID, details: ProjectDetails?) throws {
        var projects = snapshot.projects
        guard let index = projects.firstIndex(where: { $0.id == id }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        let existing = projects[index]
        projects[index] = try ClientProject(id: id, companyID: existing.companyID, name: existing.name, details: details)
        try save(companies: snapshot.companies, projects: projects, invoices: snapshot.invoices)
    }
}
