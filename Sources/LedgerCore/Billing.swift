import Foundation

public extension InvoiceWorkspace {
    /// Passing an existing draft ID updates it in place. A copy always gets a fresh identity.
    @discardableResult
    mutating func writeDraft(projectID: UUID, editing id: UUID? = nil, total: Money, lines: [InvoiceLine],
                             issued: Date, due: Date, details: InvoiceDetails, billingCycle: BillingCycle? = nil) throws -> Invoice {
        guard let project = snapshot.projects.first(where: { $0.id == projectID }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        let draft = try Invoice(id: id ?? UUID(), companyID: project.companyID, projectID: projectID,
                                total: total, issued: issued, due: due, isDraft: true, lines: lines, details: details,
                                billingCycle: id.map { existing in snapshot.invoices.first { $0.id == existing }?.billingCycle } ?? billingCycle)
        var invoices = snapshot.invoices
        if let id {
            guard let index = invoices.firstIndex(where: { $0.id == id }) else {
                throw InvoiceWorkspaceError.invoiceNotFound
            }
            guard invoices[index].isDraft else { throw InvoiceWorkspaceError.invoiceAlreadyIssued }
            guard invoices[index].projectID == projectID else { throw InvoiceWorkspaceError.invalidProject }
            invoices[index] = draft
        } else {
            invoices.append(draft)
        }
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: invoices)
        return draft
    }

    @discardableResult
    mutating func issue(invoiceID: UUID, number: String, timeZone: TimeZone = .current) throws -> Invoice {
        var invoices = snapshot.invoices
        guard let index = invoices.firstIndex(where: { $0.id == invoiceID }) else {
            throw InvoiceWorkspaceError.invoiceNotFound
        }
        let draft = invoices[index]
        guard draft.isDraft else { throw InvoiceWorkspaceError.invoiceAlreadyIssued }
        let invoice = try Invoice(id: draft.id, companyID: draft.companyID, projectID: draft.projectID,
                                  total: draft.total, issued: draft.issued, due: draft.due, lines: draft.lines,
                                  details: draft.details, number: number.trimmingCharacters(in: .whitespacesAndNewlines),
                                  issuanceZone: timeZone.identifier, billingCycle: draft.billingCycle)
        invoices[index] = invoice
        try save(companies: snapshot.companies, projects: snapshot.projects, invoices: invoices)
        return invoice
    }
}
