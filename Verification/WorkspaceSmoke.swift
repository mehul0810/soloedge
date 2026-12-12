import Foundation

@main struct WorkspaceSmoke {
    static func main() throws {
        let args = CommandLine.arguments
        precondition(args.count == 3, "Usage: WorkspaceSmoke create|reopen TEMP_FILE")
        let store = try LedgerFileStore(fileURL: URL(fileURLWithPath: args[2]))
        var workspace = try InvoiceWorkspace(store: store)
        let amount = "12999.1234567890123456789"
        switch args[1] {
        case "create":
            precondition(workspace.snapshot.companies.isEmpty && workspace.snapshot.invoices.isEmpty)
            let company = try workspace.addCompany(name: "Example Company")
            let project = try workspace.addProject(name: "Example Project", companyID: company.id)
            let day = Date(timeIntervalSinceReferenceDate: 823_200_000)
            let draft = try workspace.addDraft(projectID: project.id, amount: amount, currency: "INR",
                                               issued: day, due: day + 86400)
            let window = DateInterval(start: day, duration: 172800)
            let draftReport = try workspace.snapshot.reconciledLedger().report(window)
            precondition(draftReport.invoiceTotals.isEmpty && draftReport.bankDeposits.isEmpty)

            let issued = try workspace.markIssued(invoiceID: draft.id)
            precondition(issued.id == draft.id && issued.companyID == draft.companyID && issued.projectID == draft.projectID)
            let bill = try workspace.snapshot.reconciledLedger().report(window)
            precondition(bill.invoiceTotals["INR"]?.invoiced == issued.total.amount)
            precondition(bill.invoiceTotals["INR"]?.outstanding == issued.total.amount)
            precondition(bill.invoiceTotals["INR"]?.received == 0 && bill.bankDeposits.isEmpty)

            try workspace.recordBankPayment(invoiceID: issued.id, amount: "500.50", receivedAt: day + 86400)
            let paid = try workspace.snapshot.reconciledLedger().report(window)
            precondition(paid.invoiceTotals["INR"]?.invoiced == issued.total.amount)
            precondition(paid.invoiceTotals["INR"]?.outstanding == Decimal(string: "12498.6234567890123456789"))
            precondition(paid.invoiceTotals["INR"]?.received == Decimal(string: "500.50"))
            print("Created fictional hierarchy; draft adds no revenue, issue adds billed, partial payment reduces outstanding.")
            let expense = try workspace.recordExpense(amount: "25.05", currency: "INR", date: day + 86400,
                                                       memo: "Fictional supplies")
            let afterExpense = try workspace.snapshot.reconciledLedger().report(window)
            precondition(afterExpense.cashActivity["INR"]?.net == Decimal(string: "475.45"))
            let monthly = try workspace.addRetainer(projectID: project.id, amountPerTerm: "500.50", currency: "INR",
                                                    monthsPerTerm: 1, startsAt: day, endsAt: day + 86400)
            let annual = try workspace.addRetainer(projectID: project.id, amountPerTerm: "1200", currency: "USD",
                                                   monthsPerTerm: 12, startsAt: day + 86400)
            let firstDay = try workspace.snapshot.reconciledLedger().report(DateInterval(start: day, duration: 86400))
            precondition(firstDay.closingMRR == ["INR": Decimal(string: "500.50")!])
            print("\(issued.id.uuidString) \(workspace.snapshot.receipts[0].reference.externalID) \(expense.id.uuidString) \(monthly.id.uuidString) \(annual.id.uuidString)")
        case "reopen":
            let snapshot = workspace.snapshot
            precondition(snapshot.companies.count == 1 && snapshot.projects.count == 1 && snapshot.invoices.count == 1)
            let company = snapshot.companies[0], project = snapshot.projects[0], invoice = snapshot.invoices[0]
            precondition(company.name == "Example Company" && project.name == "Example Project")
            precondition(project.companyID == company.id && invoice.projectID == project.id && invoice.companyID == company.id)
            precondition(invoice.total.decimalText == amount && invoice.total.currency == "INR" && !invoice.isDraft)
            precondition(snapshot.receipts.count == 1 && snapshot.receipts[0].invoiceID == invoice.id)
            precondition(snapshot.receipts[0].gross.decimalText == "500.5")
            let paid = try snapshot.reconciledLedger().report(DateInterval(start: invoice.issued, duration: 172800))
            precondition(paid.invoiceTotals["INR"]?.received == Decimal(string: "500.50"))
            precondition(paid.invoiceTotals["INR"]?.outstanding == Decimal(string: "12498.6234567890123456789"))
            print("A fresh process reopened the linked invoice and payment, retaining exact billed and outstanding amounts.")
            precondition(snapshot.expenses.count == 1 && snapshot.expenses[0].memo == "Fictional supplies")
            precondition(paid.cashActivity["INR"]?.net == Decimal(string: "475.45"))
            precondition(snapshot.retainers.count == 2 && snapshot.retainers.allSatisfy { $0.projectID == project.id })
            precondition(snapshot.retainers[0].amountPerTerm.decimalText == "500.5")
            precondition(paid.closingMRR == ["USD": 100] && paid.invoiceTotals["USD"] == nil)
            print("Reopened the linked retainers. The ended monthly term is excluded, and USD 1200 per year reports USD 100 closing MRR.")
            print("\(invoice.id.uuidString) \(snapshot.receipts[0].reference.externalID) \(snapshot.expenses[0].id.uuidString) \(snapshot.retainers[0].id.uuidString) \(snapshot.retainers[1].id.uuidString)")
        default:
            preconditionFailure("Expected create or reopen")
        }
    }
}
