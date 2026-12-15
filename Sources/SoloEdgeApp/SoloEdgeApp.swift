import Foundation
import LedgerCore
import SwiftUI

@main
struct SoloEdgeApp: App {
    var body: some Scene {
        Window("SoloEdge", id: "workspace") {
            WorkspaceView()
        }
        .defaultSize(width: 1120, height: 760)
    }
}

private struct WorkspaceView: View {
    @State private var page = WorkspacePage.overview
    @State private var searching = false
    private struct DraftRequest: Identifiable {
        let id = UUID()
        var original: Invoice?
        var editing = false
    }
    private struct CorrectionRequest: Identifiable {
        let id = UUID()
        let entry: LedgerEntry
    }
    @State private var draft: DraftRequest?
    @State private var correction: CorrectionRequest?
    @State private var draftFailure: String?
    @State private var record: RecordSearch.Result?
    @State private var month = Date.now
    @State private var currency = ""
    private var focusedInvoice: UUID? { record?.invoice }
    @State private var zone = TimeZone.current
    private var accounting: Calendar { AccountingCalendar.calendar(in: zone) }
    @State private var model: InvoiceWorkspace?
    @State private var demoMode = false
    @State private var companyID: UUID?
    @State private var projectID: UUID?
    @State private var companyName = ""
    @State private var projectName = ""
    @State private var failure: String?
    @State private var recovery: RecoveryLibrary?
    @State private var recoveredURL: URL?
    @State private var demoDirectory: URL?

    var body: some View {
        Group {
            if let snapshot = model?.snapshot {
                NavigationSplitView {
                    List(selection: $page) {
                        sidebar([.overview])
                        Section("Business") { sidebar([.clients, .projects, .invoices, .retainers]) }
                        Section("Money") { sidebar([.payments, .payouts, .expenses]) }
                        Section("Workspace") { sidebar([.reports, .corrections, .transfers, .settings]) }
                    }
                    .navigationSplitViewColumnWidth(min: 182, ideal: 205, max: 260)
                    .safeAreaInset(edge: .bottom) {
                        Label(demoMode ? "Demo ledger" : "Local ledger", systemImage: "internaldrive")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                } detail: {
                    VStack(spacing: 0) {
                        if demoMode {
                            Text("Disposable demo workspace. Your regular SoloEdge ledger is not open.")
                                .font(.callout).padding(8).frame(maxWidth: .infinity)
                                .background(.yellow.opacity(0.14)).accessibilityAddTraits(.isHeader)
                        }
                        if let recoveredURL {
                            Text("Editing recovered copy · " + recoveredURL.lastPathComponent + " · Restart to return to the original location.")
                                .font(.callout).padding(8).frame(maxWidth: .infinity)
                                .background(.orange.opacity(0.14)).accessibilityAddTraits(.isHeader)
                        }
                        if page == .overview {
                            OverviewView(snapshot: snapshot, navigate: { page = $0 },
                                         anchor: $month, selection: $currency, openRecord: openRecord)
                        } else {
                            if record?.transaction != nil || record?.expense != nil {
                                HStack {
                                    Text("Showing one matching record").foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Show All") { record = nil }
                                }.padding(.horizontal).padding(.top, 12)
                            }
                            Form { content(snapshot) }.formStyle(.grouped)
                        }
                    }
                    .navigationTitle(page.rawValue)
                    .toolbar {
                        Button("Search", systemImage: "magnifyingglass") { searching = true }
                            .keyboardShortcut("f").help("Search all records (⌘F)")
                        Button("New Invoice", systemImage: "plus") {
                            if snapshot.companies.isEmpty { page = .clients }
                            else if projectID == nil { page = .projects }
                            else { draft = DraftRequest() }
                        }
                        .labelStyle(.titleAndIcon).keyboardShortcut("n")
                        .help("Create an invoice draft (⌘N)")
                    }
                }
                .id(recoveredURL)
                .onChange(of: page) {
                    if record?.page != page { record = nil }
                }
                .onChange(of: companyID) {
                    let projects = snapshot.projects.filter { $0.companyID == companyID }
                    if !projects.contains(where: { $0.id == projectID }) {
                        projectID = projects.first?.id
                    }
                }
                .frame(minWidth: 800, minHeight: 530)
                .sheet(isPresented: $searching) {
                    RecordSearch(snapshot: snapshot, select: openRecord)
                }
                .sheet(item: $correction) { request in
                    CorrectionEditor(original: request.entry, snapshot: snapshot, save: { replacement, reason, attachment in
                        guard model != nil else { throw BillingError.invalidCorrection }
                        try model?.correct(request.entry, replacingWith: replacement, reason: reason, attachment: attachment)
                        record = nil
                        correction = nil
                        if case .invoice(let copy) = replacement {
                            record = .init(page: .invoices, title: "Replacement draft", invoice: copy.id)
                        }
                    }, message: message)
                }
                .sheet(item: $draft) { request in
                    if let projectID {
                        draftEditor(snapshot, projectID: projectID, request: request)
                    }
                }
            } else if let failure {
                Form {
                    Section("Could not open the ledger") {
                        Label(failure, systemImage: "exclamationmark.triangle")
                        if demoMode { Text("Disposable demo workspace. Recovered copies are temporary.") }
                    }
                    if let recovery { backupSection(recovery, canSave: false) }
                }
                .formStyle(.grouped)
                .frame(minWidth: 660, minHeight: 480)
            } else {
                ProgressView("Opening ledger")
            }
        }
        .environment(\.calendar, accounting)
        .environment(\.timeZone, zone)
        .task {
            if model == nil { loadWorkspace() }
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

    private func openRecord(_ result: RecordSearch.Result) {
        searching = false
        if let id = result.company { companyID = id }
        if let id = result.project { projectID = id }
        record = result
        page = result.page
    }

    private func reviewCorrection(_ entry: LedgerEntry) {
        correction = CorrectionRequest(entry: entry)
    }

    private func sidebar(_ pages: [WorkspacePage]) -> some View {
        ForEach(pages, id: \.self) { item in
            Label(item.rawValue, systemImage: item.symbol).tag(item)
        }
    }

    @ViewBuilder
    private func content(_ snapshot: LedgerSnapshot) -> some View {
        switch page {
        case .overview: EmptyView()
        case .clients:
            Section("Companies") {
                Picker("Company", selection: $companyID) {
                    Text("Select company").tag(nil as UUID?)
                    ForEach(snapshot.companies) { Text($0.name).tag(Optional($0.id)) }
                }
                TextField("New company name", text: $companyName)
                Button("Add Company", action: addCompany)
                    .disabled(companyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Section("Client directory") {
                ForEach(snapshot.companies) { company in
                    Button {
                        companyID = company.id
                        projectID = snapshot.projects.first { $0.companyID == company.id }?.id
                        page = .projects
                    } label: {
                        Label(company.name, systemImage: "building.2")
                    }
                }
            }
        case .projects:
            Section("Client") {
                Picker("Company", selection: $companyID) {
                    Text("Select company").tag(nil as UUID?)
                    ForEach(snapshot.companies) { Text($0.name).tag(Optional($0.id)) }
                }
                if snapshot.companies.isEmpty { Button("Add a Client") { page = .clients } }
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
            if projectID != nil {
                Button("View Project Invoices") { page = .invoices }
            }
        case .invoices, .retainers:
            Section("Client and project") {
                Picker("Company", selection: $companyID) {
                    Text("Select company").tag(nil as UUID?)
                    ForEach(snapshot.companies) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Project", selection: $projectID) {
                    Text("Select project").tag(nil as UUID?)
                    ForEach(snapshot.projects.filter { $0.companyID == companyID }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                .disabled(companyID == nil)
                if projectID == nil {
                    Button("Set Up a Project") { page = snapshot.companies.isEmpty ? .clients : .projects }
                }
            }
            if page == .invoices {
                Section("Saved invoices") {
                    if projectID != nil { Button("New Invoice Draft…") { draft = DraftRequest() } }
                    invoiceList(snapshot)
                }
                hiddenLegacyNotice(snapshot)
            } else {
                if let projectID {
                    RetainerSection(correct: reviewCorrection, apply: { change in
                        guard model != nil else { throw BillingError.invalidCorrection }
                        try model?.applyRetainerChange(change)
                    }, upgrade: !snapshot.requiresBillingFormat, retainers: snapshot.retainers.filter { $0.projectID == projectID }) {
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
            }
        case .payments:
            Section {
                Button("Record a Payment on an Invoice") { page = .invoices }
                Button("Import Payments…") { page = .transfers }
            }
            ReceiptHistory(correct: reviewCorrection, snapshot: snapshot, selection: record?.transaction)
        case .payouts:
            PlatformSettlementSection(correct: reviewCorrection, snapshot: snapshot, matching: record?.transaction) { source, reference, receipts, amount, currency, date in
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
        case .expenses:
            ExpenseSection(correct: reviewCorrection, snapshot: snapshot, matching: record?.expense, message: message) { item in
                guard model != nil else { throw BillingError.invalidCorrection }
                try model?.recordExpense(amount: item.amount, currency: item.currency, date: item.date, memo: item.memo,
                                         category: item.category, cadence: item.cadence, receipt: item.receipt,
                                         repeating: item.previous)
                record = nil
            }
        case .reports:
            BusinessReportSection(snapshot: snapshot, anchorDate: $month)
        case .transfers:
            PaymentImportSection(snapshot: snapshot) { preview, confirmed in
                guard model != nil else { throw PaymentCSVError.stalePreview }
                return try model?.commitPaymentImport(preview, confirmingPossibleDuplicates: confirmed) ?? 0
            }
            if let recovery { backupSection(recovery, canSave: !snapshot.isEmpty) }
        case .corrections:
            Section {
                Text("Open an invoice, payment, payout, expense or retainer to correct it. Changes update the original reporting periods. Reversed references stay reserved.")
                    .foregroundStyle(.secondary)
            }
            CorrectionHistory(corrections: snapshot.corrections, attachments: snapshot.expenseReceipts)
        case .settings:
            AccountingSettings(zone: $zone, demo: demoMode)
        }
    }

    private func draftEditor(_ snapshot: LedgerSnapshot, projectID: UUID, request: DraftRequest) -> some View {
        Form {
            Section("Invoice for") {
                Text(snapshot.projects.first { $0.id == projectID }?.name ?? "")
                Text(snapshot.companies.first { $0.id == companyID }?.name ?? "").foregroundStyle(.secondary)
            }
            if !snapshot.requiresBillingFormat {
                Text("Saving uses format 3. Older builds cannot open it. Save a private backup first if you need to return to an older build.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            InvoiceDraftSection(original: request.original, editing: request.editing) { entry, issued, due, details in
                guard model != nil else { throw InvoiceWorkspaceError.invalidProject }
                let total: Money
                let items: [InvoiceLine]
                switch entry {
                case let .total(amount, currency):
                    total = try Money(exactText: amount, currency: currency)
                    items = []
                case let .itemized(lines):
                    total = try InvoiceLine.total(for: lines)
                    items = lines
                }
                let saved = try model?.writeDraft(projectID: projectID, editing: request.editing ? request.original?.id : nil,
                                                  total: total, lines: items, issued: issued, due: due, details: details)
                record = .init(page: .invoices, title: "Draft", invoice: saved?.id)
                draft = nil
                page = .invoices
            } showError: { error in
                draftFailure = message(for: error)
            }
        }
        .formStyle(.grouped)
        .frame(width: 610, height: 620)
        .interactiveDismissDisabled()
        .alert("Could not save draft", isPresented: Binding(get: { draftFailure != nil },
                                                           set: { if !$0 { draftFailure = nil } })) {
            Button("OK") { draftFailure = nil }
        } message: { Text(draftFailure ?? "") }
    }

    @ViewBuilder
    private func invoiceList(_ snapshot: LedgerSnapshot) -> some View {
        let invoices = projectID.map { id in snapshot.invoices.filter { $0.projectID == id } } ?? []
        if invoices.isEmpty {
            Text(projectID == nil ? "Select a project to see its invoices." : "No invoices for this project.")
                .foregroundStyle(.secondary)
        }
        let grouped = Dictionary(grouping: snapshot.receipts, by: \.invoiceID)
        let received = snapshot.receipts.reduce(into: [UUID: Decimal]()) {
            $0[$1.invoiceID, default: 0] += $1.gross.amount
        }
        let nextNumber = snapshot.nextInvoiceNumber
        let ordered = invoices.reversed().sorted { $0.id == focusedInvoice && $1.id != focusedInvoice }
        ForEach(ordered, id: \.id) { invoice in
            SavedInvoiceRow(invoice: invoice, focused: focusedInvoice == invoice.id,
                            receipts: grouped[invoice.id] ?? [], received: received[invoice.id, default: 0],
                            suggestedNumber: nextNumber,
                            exportPreview: { exportInvoice(invoice, from: snapshot) },
                            exportFinal: { exportInvoice(invoice, from: snapshot, final: true) },
                            edit: { draft = DraftRequest(original: invoice, editing: true) },
                            duplicate: { draft = DraftRequest(original: invoice) },
                            correct: { reviewCorrection(.invoice(invoice)) }) { number in
                do { try model?.issue(invoiceID: invoice.id, number: number, timeZone: zone) } catch { present(error) }
            } recordPayment: { amount, date, reference in
                do {
                    try model?.recordBankPayment(invoiceID: invoice.id, amount: amount, receivedAt: date, reference: reference)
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

    private func backupSection(_ library: RecoveryLibrary, canSave: Bool) -> some View {
        LedgerBackupSection(library: library, openCopy: { url in
            let copy = try library.open(url)
            failure = nil
            model = copy
            recoveredURL = url
            companyName = ""
            projectName = ""
            currency = ""
            record = nil
            companyID = copy.snapshot.companies.first?.id
            projectID = copy.snapshot.projects.first(where: { $0.companyID == companyID })?.id
            page = .overview
        }, canSave: canSave, canRestore: model?.canRestoreBackup == true) { url in
            guard let model else { throw LedgerStorageError.invalidFileURL }
            try model.saveBackup(to: url)
        } restore: { preview in
            guard model != nil else { throw LedgerStorageError.invalidFileURL }
            try model?.restoreBackup(preview)
            companyID = model?.snapshot.companies.first?.id
            projectID = model?.snapshot.projects.first(where: { $0.companyID == companyID })?.id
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
            if !location.isDemo {
                zone = try AccountingCalendar.resolve(in: .standard, initial: .current)
            }
            demoMode = location.isDemo
            demoDirectory = location.isDemo ? location.fileURL.deletingLastPathComponent() : nil
            recovery = RecoveryLibrary(location: location)
            model = try InvoiceWorkspace(store: store)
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

    private func exportInvoice(_ invoice: Invoice, from snapshot: LedgerSnapshot, final: Bool = false) {
        do {
            let render = final ? InvoicePDF.renderFinal : InvoicePDF.render
            let data = try render(invoice.id, snapshot, accounting.timeZone)
            let status = invoice.isDraft ? "draft" : "issued"
            var pdfFilename = "SoloEdge-\(status)-preview-\(invoice.id.uuidString.prefix(8))"
            if final, let number = invoice.number {
                pdfFilename = "Invoice-" + number.replacingOccurrences(of: "/", with: "%2F")
            }
            InvoicePDFExport.save(data, filename: pdfFilename, demoDirectory: demoDirectory) {
                if final {
                    guard let model else { throw LedgerStorageError.staleWorkspace }
                    try model.requireActiveInvoice(invoice)
                }
            } onFailure: { failure = $0 }
        } catch {
            failure = "Could not generate the invoice PDF. Check that the invoice has a client company and project."
        }
    }

    private func present(_ error: any Error) {
        failure = message(for: error)
    }

    private func message(for error: any Error) -> String {
        switch error {
        case ExpenseError.invalidReceipt: "Choose a valid PDF, JPEG or PNG receipt."
        case ExpenseError.receiptTooLarge: "Choose a receipt up to 4 MiB."
        case ExpenseError.invalidSchedule, ExpenseError.staleOccurrence: "Review the latest occurrence in Expenses before continuing."
        case BillingError.invalidNumber: "Start with a letter or digit. Use up to 32 letters, digits, hyphens, underscores or slashes."
        case BillingError.duplicateNumber: "This invoice number is already issued or voided. Choose another number."
        case BillingError.incompleteInvoice: "Edit the draft and add seller details and payment terms."
        case BillingError.missingReason: "Enter a reason for the correction."
        case BillingError.paymentAttached: "Reverse this invoice’s payments in Payments before voiding it."
        case BillingError.settledPayment: "Reverse the linked deposit in Platform Payouts before correcting this payment."
        case BillingError.unchanged: "Change at least one value or choose Reverse entry."
        case BillingError.invalidCorrection: "The record or its history no longer matches. Reopen the ledger and review Corrections."
        case BillingError.reversedReference: "This reference was reversed. Review Corrections and use a new reference."
        case LedgerError.invalidCurrency: "Enter a valid three-letter currency code, such as INR or USD."
        case LedgerError.invalidMoney: "Use positive decimal amounts without grouping separators. Check that the amounts can be combined exactly."
        case LedgerError.invalidPayment:
            "Enter a payment dated on or after the invoice date that does not exceed the outstanding amount."
        case InvoiceWorkspaceError.invoiceNotIssued: "Mark this draft as issued before recording a payment."
        case InvoiceWorkspaceError.invoiceAlreadyIssued: "This invoice is already marked as issued."
        case InvoiceWorkspaceError.invoiceNotFound: "The invoice no longer exists."
        case InvoiceLineError.emptyDescription: "Enter a description for each line."
        case InvoiceLineError.currencyMismatch: "All lines must use the invoice currency."
        case InvoiceLineError.inexactTotal: "These amounts cannot be added exactly. Review the line amounts."
        case LedgerStorageError.backupTooLarge: "This change would exceed the 32 MiB backup limit. Your existing ledger was not changed."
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
    @Environment(\.calendar) private var accounting
    let invoice: Invoice
    let focused: Bool
    @State private var expanded = false
    let receipts: [ClientReceipt]
    let received: Decimal
    let suggestedNumber: String
    let exportPreview: () -> Void
    let exportFinal: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let correct: () -> Void
    let markIssued: (String) -> Void
    @State private var number: String?
    private var proposedNumber: String { number ?? suggestedNumber }
    let recordPayment: (String, Date, String) -> Bool
    let recordPlatformReceipt: (String, String, String, String, String, Date) -> Bool
    @State private var confirmIssuing = false
    @State private var amount = ""
    @State private var reference = ""
    @State private var confirmPayment = false
    @State private var receivedOn = Date.now

    private func matchesPayment(_ text: String, on date: Date) -> Bool {
        guard let money = try? Money(exactText: text, currency: invoice.total.currency) else { return false }
        return receipts.contains { $0.gross == money && accounting.isDate($0.receivedAt, inSameDayAs: date) }
    }

    private func savePayment() {
        if recordPayment(amount, accounting.startOfDay(for: receivedOn), reference) {
            amount = ""
            reference = ""
        }
    }

    private var outstanding: Decimal { invoice.total.amount - received }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            let printCalendar = invoice.issuanceZone.flatMap(TimeZone.init(identifier:)).map(AccountingCalendar.calendar(in:)) ?? accounting
            LabeledContent("Invoice date", value: invoice.issued.accountingDate(printCalendar))
            LabeledContent("Due date", value: invoice.due.accountingDate(printCalendar))
            if let zone = invoice.issuanceZone, zone != accounting.timeZone.identifier {
                Text("Printed dates use " + zone + ". Reports use " + accounting.timeZone.identifier + ".")
                    .foregroundStyle(.secondary)
            }
            if !invoice.isDraft {
                LabeledContent("Invoice ID") {
                    Text(invoice.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            ForEach(invoice.lines) { line in
                LabeledContent(line.description, value: "\(line.amount.currency) \(line.amount.decimalText)")
                    .monospacedDigit()
            }
            if let details = invoice.details {
                if !details.seller.isEmpty { LabeledContent("From", value: details.seller) }
                if !details.billTo.isEmpty { LabeledContent("Bill to", value: details.billTo) }
                if !details.terms.isEmpty { LabeledContent("Payment terms", value: details.terms) }
                if !details.note.isEmpty { LabeledContent("Notes", value: details.note) }
            }
            HStack {
                Button("Export PDF Preview…", action: exportPreview)
                Button("Duplicate…", action: duplicate)
            }
            if invoice.isDraft {
                HStack {
                    Button("Edit Draft…", action: edit)
                    Button("Discard Draft…", action: correct)
                }
                if invoice.details?.isComplete == true {
                    TextField("Invoice number", text: Binding(get: { proposedNumber }, set: { number = $0 }))
                    Button("Mark as Issued") { confirmIssuing = true }
                        .disabled(proposedNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .confirmationDialog("Issue \(proposedNumber)?", isPresented: $confirmIssuing) {
                            Button("Mark as Issued") { markIssued(proposedNumber) }
                        } message: {
                            Text("This locks the invoice and adds it to billed revenue. The number stays reserved even if voided. Nothing is sent.")
                        }
                } else {
                    Text("Edit the draft to add seller details and payment terms before issuing.")
                        .foregroundStyle(.secondary)
                }
            } else {
                if let number = invoice.number {
                    LabeledContent("Invoice number", value: number)
                    Button("Export Final PDF…", action: exportFinal).buttonStyle(.borderedProminent)
                } else {
                    Text("Legacy invoice without a number. Only a preview is available.").foregroundStyle(.secondary)
                }
                Button("Void or Replace Invoice…", action: correct)
                    .disabled(!receipts.isEmpty)
                if !receipts.isEmpty {
                    Text("Reverse attached payments in Payments before voiding this invoice.").foregroundStyle(.secondary)
                }
                LabeledContent("Received", value: "\(invoice.total.currency) \(received)")
                LabeledContent("Outstanding", value: "\(invoice.total.currency) \(outstanding)")
                if outstanding > 0 {
                    TextField("Bank payment amount (\(invoice.total.currency))", text: $amount)
                    TextField("Bank reference (optional)", text: $reference)
                    DatePicker("Received date", selection: $receivedOn, displayedComponents: .date)
                    Button("Record Bank Payment") {
                        if matchesPayment(amount, on: receivedOn) {
                            confirmPayment = true
                        } else { savePayment() }
                    }
                    .disabled(amount.isEmpty)
                    .confirmationDialog("Another payment has this date and amount. Record a separate payment?",
                                        isPresented: $confirmPayment) {
                        Button("Record Separate Payment", action: savePayment)
                    }
                    PlatformReceiptForm(currency: invoice.total.currency, isDuplicate: matchesPayment, save: recordPlatformReceipt)
                }
            }
        } label: {
            LabeledContent {
                Text("\(invoice.total.currency) \(invoice.total.decimalText)").monospacedDigit()
            } label: {
                VStack(alignment: .leading) {
                    Text(invoice.isDraft ? "Draft" : (invoice.number ?? "Invoice") + (outstanding == 0 ? " · Paid" : " · Issued"))
                    Text("\(invoice.issued.accountingDate(accounting)) · \(invoice.id.uuidString.prefix(8))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: focused, initial: true) { if focused { expanded = true } }
    }
}

extension Date {
    func accountingDate(_ calendar: Calendar) -> String {
        formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone))
    }
}
