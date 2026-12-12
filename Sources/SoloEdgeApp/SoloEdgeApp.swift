import Foundation
import LedgerCore
import SwiftUI

@main
struct SoloEdgeApp: App {
    var body: some Scene {
        Window("SoloEdge", id: "workspace") {
            WorkspaceView()
        }
        .defaultSize(width: 720, height: 640)
    }
}

private struct WorkspaceView: View {
    @State private var model: InvoiceWorkspace?
    @State private var demoMode = false
    @State private var companyID: UUID?
    @State private var projectID: UUID?
    @State private var companyName = ""
    @State private var projectName = ""
    @State private var failure: String?
    @State private var exportedPDF: InvoicePDFExport?
    @State private var choosingPDFDestination = false
    @State private var pdfFilename = "SoloEdge-invoice-preview"

    var body: some View {
        Group {
            if let snapshot = model?.snapshot {
                Form {
                    if demoMode {
                        Section {
                            Text("Disposable demo workspace. Your regular SoloEdge ledger is not open.")
                                .accessibilityAddTraits(.isHeader)
                        }
                    }

                    Section("Companies") {
                        Picker("Company", selection: $companyID) {
                            Text("Select company").tag(nil as UUID?)
                            ForEach(snapshot.companies) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .onChange(of: companyID) {
                            let projects = snapshot.projects.filter { $0.companyID == companyID }
                            if !projects.contains(where: { $0.id == projectID }) {
                                projectID = projects.first?.id
                            }
                        }
                        TextField("New company name", text: $companyName)
                        Button("Add Company", action: addCompany)
                            .disabled(companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Section("Projects") {
                        Picker("Project", selection: $projectID) {
                            Text("Select project").tag(nil as UUID?)
                            ForEach(snapshot.projects.filter { $0.companyID == companyID }) {
                                Text($0.name).tag(Optional($0.id))
                            }
                        }
                        TextField("New project name", text: $projectName)
                        Button("Add Project", action: addProject)
                            .disabled(projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .disabled(companyID == nil)

                    if let projectID {
                        InvoiceDraftSection { entry, issued, due in
                            guard model != nil else { throw InvoiceWorkspaceError.invalidProject }
                            switch entry {
                            case let .total(amount, currency):
                                try model?.addDraft(projectID: projectID, amount: amount, currency: currency,
                                                    issued: issued, due: due)
                            case let .itemized(lines):
                                try model?.addDraft(projectID: projectID, lines: lines, issued: issued, due: due)
                            }
                        } showError: { error in
                            present(error)
                        }
                        .id(projectID)
                    }

                    Section("Saved invoices") {
                        invoiceList(snapshot)
                    }
                    hiddenLegacyNotice(snapshot)

                    ExpenseSection(snapshot: snapshot) { amount, currency, date, memo in
                        do {
                            try model?.recordExpense(amount: amount, currency: currency, date: date, memo: memo)
                            return true
                        } catch {
                            present(error)
                            return false
                        }
                    }

                    if let projectID {
                        RetainerSection(retainers: snapshot.retainers.filter { $0.projectID == projectID }) {
                            amount, currency, term, start, end in
                            do {
                                try model?.addRetainer(projectID: projectID, amountPerTerm: amount, currency: currency,
                                                       monthsPerTerm: term, startsAt: start, endsAt: end)
                                return true
                            } catch {
                                present(error)
                                return false
                            }
                        }
                        .id(projectID)
                    }

                    PlatformSettlementSection(snapshot: snapshot) { source, reference, receipts, amount, currency, date in
                        do {
                            try model?.recordPlatformSettlement(source: source, reference: reference,
                                                               receiptReferences: receipts, bankAmount: amount,
                                                               bankCurrency: currency, depositedAt: date)
                            return true
                        } catch {
                            present(error)
                            return false
                        }
                    }

                    PaymentImportSection(snapshot: snapshot) { preview in
                        guard model != nil else { throw PaymentCSVError.stalePreview }
                        return try model?.commitPaymentImport(preview) ?? 0
                    }

                    BusinessReportSection(snapshot: snapshot)

                    LedgerBackupSection(canSave: !snapshot.isEmpty, canRestore: model?.canRestoreBackup == true) { url in
                        guard let model else { throw LedgerStorageError.invalidFileURL }
                        try model.saveBackup(to: url)
                    } restore: { preview in
                        guard model != nil else { throw LedgerStorageError.invalidFileURL }
                        try model?.restoreBackup(preview)
                        companyID = model?.snapshot.companies.first?.id
                        projectID = model?.snapshot.projects.first(where: { $0.companyID == companyID })?.id
                    }
                }
                .formStyle(.grouped)
            } else if let failure {
                ContentUnavailableView("Could not open the ledger", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else {
                ProgressView("Opening ledger")
            }
        }
        .task {
            if model == nil { loadWorkspace() }
        }
        .fileExporter(isPresented: $choosingPDFDestination, document: exportedPDF,
                      contentType: .pdf, defaultFilename: pdfFilename) { result in
            exportedPDF = nil
            if case let .failure(error) = result,
               (error as? CocoaError)?.code != .userCancelled {
                failure = "The PDF could not be exported. Your ledger was not changed."
            }
        }
        .alert("Could not complete the action", isPresented: Binding(
            get: { model != nil && failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    @ViewBuilder
    private func invoiceList(_ snapshot: LedgerSnapshot) -> some View {
        let invoices = projectID.map { id in snapshot.invoices.filter { $0.projectID == id } } ?? []
        if invoices.isEmpty {
            Text(projectID == nil ? "Select a project to see its invoices." : "No invoices for this project.")
                .foregroundStyle(.secondary)
        }
        let received = snapshot.receipts.reduce(into: [UUID: Decimal]()) {
            $0[$1.invoiceID, default: 0] += $1.gross.amount
        }
        ForEach(invoices.reversed(), id: \.id) { invoice in
            SavedInvoiceRow(invoice: invoice, received: received[invoice.id, default: 0], exportPreview: {
                exportInvoice(invoice, from: snapshot)
            }) {
                do { try model?.markIssued(invoiceID: invoice.id) } catch { present(error) }
            } recordPayment: { amount, date in
                do {
                    try model?.recordBankPayment(invoiceID: invoice.id, amount: amount, receivedAt: date)
                    return true
                } catch {
                    present(error)
                    return false
                }
            } recordPlatformReceipt: { platform, account, reference, gross, fee, date in
                do {
                    try model?.recordPlatformPayment(invoiceID: invoice.id, platform: platform, account: account,
                                                     reference: reference, gross: gross, fee: fee, receivedAt: date)
                    return true
                } catch {
                    present(error)
                    return false
                }
            }
        }
    }

    @ViewBuilder
    private func hiddenLegacyNotice(_ snapshot: LedgerSnapshot) -> some View {
        let projects = Set(snapshot.projects.map(\.id))
        if snapshot.invoices.contains(where: { !projects.contains($0.projectID) }) {
            Text("Older invoices without a named project are kept in the ledger but not shown here.")
                .foregroundStyle(.secondary)
        }
    }

    private func loadWorkspace() {
        do {
            let location = try LedgerLaunchLocation.prepare(arguments: Array(CommandLine.arguments.dropFirst()),
                                                            applicationSupport: {
                try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
            })
            let store = try LedgerFileStore(fileURL: location.fileURL)
            model = try InvoiceWorkspace(store: store)
            demoMode = location.isDemo
            companyID = model?.snapshot.companies.first?.id
            projectID = model?.snapshot.projects.first(where: { $0.companyID == companyID })?.id
        } catch {
            failure = CommandLine.arguments.count > 1
                ? "The demo workspace could not be opened safely. The regular ledger was not opened."
                : "Your records were not changed. Check that the SoloEdge data file is readable and supported."
        }
    }

    private func addCompany() {
        do {
            companyID = try model?.addCompany(name: companyName).id
            companyName = ""
        } catch { present(error) }
    }

    private func addProject() {
        guard let companyID else { return }
        do {
            projectID = try model?.addProject(name: projectName, companyID: companyID).id
            projectName = ""
        } catch { present(error) }
    }

    private func exportInvoice(_ invoice: Invoice, from snapshot: LedgerSnapshot) {
        do {
            let data = try InvoicePDF.render(invoiceID: invoice.id, in: snapshot, timeZone: .current)
            exportedPDF = InvoicePDFExport(data: data)
            let status = invoice.isDraft ? "draft" : "issued"
            pdfFilename = "SoloEdge-\(status)-preview-\(invoice.id.uuidString.prefix(8))"
            choosingPDFDestination = true
        } catch {
            failure = "Could not generate a PDF preview. Check that the invoice has a client company and project."
        }
    }

    private func present(_ error: any Error) {
        failure = switch error {
        case LedgerError.invalidCurrency: "Enter a valid three-letter currency code, such as INR or USD."
        case LedgerError.invalidMoney: "Enter a positive amount using a decimal point and no grouping separators."
        case LedgerError.invalidPayment:
            "Enter a payment dated on or after the invoice date that does not exceed the outstanding amount."
        case InvoiceWorkspaceError.invoiceNotIssued: "Mark this draft as issued before recording a payment."
        case InvoiceWorkspaceError.invoiceAlreadyIssued: "This invoice is already marked as issued."
        case InvoiceWorkspaceError.invoiceNotFound: "The invoice no longer exists."
        case InvoiceLineError.emptyDescription: "Enter a description for each line."
        case InvoiceLineError.currencyMismatch: "All lines must use the invoice currency."
        case InvoiceLineError.inexactTotal: "These amounts cannot be added exactly. Review the line amounts."
        case LedgerStorageError.staleWorkspace:
            "Another session changed the ledger. Quit and reopen SoloEdge before making this change again."
        case LedgerStorageError.writerBusy:
            "Another session is saving the ledger. Wait briefly, then try again."
        case LedgerError.invalidDates: "The due date cannot be before the invoice date."
        case ReconciliationError.invalidReference: "Enter a platform, account, and unique transaction reference."
        case ReconciliationError.invalidFee: "The fee cannot exceed the gross receipt."
        case ReconciliationError.invalidPayout:
            "Match receipts from one platform account and currency. The deposit date must not precede the receipts. Same-currency deposits must equal the net receipts."
        case ReconciliationError.alreadySettled: "One or more selected receipts already belong to a payout."
        case LedgerStorageError.duplicateRecord: "That transaction reference is already recorded for this platform account."
        case ReconciliationError.invalidRetainer: "The first inactive date must be after the start date."
        case InvoiceWorkspaceError.emptyName: "Enter a name before saving."
        case InvoiceWorkspaceError.invalidProject: "Select an existing company and project."
        default: "Your previous records were not changed. Check that the ledger can be saved, then try again."
        }
    }
}

private struct SavedInvoiceRow: View {
    let invoice: Invoice
    let received: Decimal
    let exportPreview: () -> Void
    let markIssued: () -> Void
    let recordPayment: (String, Date) -> Bool
    let recordPlatformReceipt: (String, String, String, String, String, Date) -> Bool
    @State private var confirmIssuing = false
    @State private var amount = ""
    @State private var receivedOn = Date.now

    private var outstanding: Decimal { invoice.total.amount - received }

    var body: some View {
        DisclosureGroup {
            LabeledContent("Invoice date", value: invoice.issued.formatted(date: .abbreviated, time: .omitted))
            LabeledContent("Due date", value: invoice.due.formatted(date: .abbreviated, time: .omitted))
            if !invoice.isDraft {
                LabeledContent("Invoice ID") {
                    Text(invoice.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            ForEach(invoice.lines) { line in
                LabeledContent(line.description, value: "\(line.amount.currency) \(line.amount.decimalText)")
                    .monospacedDigit()
            }
            Button("Export PDF Preview…", action: exportPreview)
            if invoice.isDraft {
                Button("Mark as Issued") { confirmIssuing = true }
                    .confirmationDialog("Mark this invoice as issued?", isPresented: $confirmIssuing) {
                        Button("Mark as Issued", action: markIssued)
                    } message: {
                        Text("This adds the amount to billed revenue in the ledger. Nothing is sent.")
                    }
            } else {
                LabeledContent("Received", value: "\(invoice.total.currency) \(received)")
                LabeledContent("Outstanding", value: "\(invoice.total.currency) \(outstanding)")
                if outstanding > 0 {
                    TextField("Bank payment amount (\(invoice.total.currency))", text: $amount)
                    DatePicker("Received date", selection: $receivedOn, displayedComponents: .date)
                    Button("Record Bank Payment") {
                        if recordPayment(amount, Calendar.current.startOfDay(for: receivedOn)) { amount = "" }
                    }
                    .disabled(amount.isEmpty)
                    PlatformReceiptForm(currency: invoice.total.currency, save: recordPlatformReceipt)
                }
            }
        } label: {
            LabeledContent(invoice.isDraft ? "Draft" : "Issued invoice") {
                Text("\(invoice.total.currency) \(invoice.total.decimalText)").monospacedDigit()
            }
        }
    }
}
