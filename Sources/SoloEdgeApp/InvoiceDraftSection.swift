import Foundation
import LedgerCore
import SwiftUI

struct InvoiceDraftSection: View {
    @Environment(\.calendar) private var accounting
    @Environment(\.dismiss) private var dismiss
    @State private var discarding = false
    @State private var switchingTo: UUID?
    @State private var services: [InvoiceLine] = []
    @State private var datedCopy = false
    private let defaults: GSTDefaults
    @State private var form: Fields
    @State private var initial: Fields
    private let editing: Bool
    private let copying: Bool
    private let billingCycle: BillingCycle?
    @State private var snapshot: LedgerSnapshot
    @State private var setup: SetupRoute?
    @State private var nextSetup: SetupRoute?
    @State private var createdProject: UUID?
    private let saveDirectory: (DirectoryDraft) throws -> LedgerSnapshot
    private let initialProject: UUID
    @State private var projectID: UUID
    @State private var invoiceID: UUID
    @State private var showPreview = false
    private let save: (Invoice) throws -> Void
    private let showError: (any Error) -> Void

    private struct DraftLine: Identifiable, Equatable {
        var id = UUID()
        var detail = ""
        var amount = ""
        var unit: InvoiceUnit?
        var quantity = ""
        var rate = ""

        func invoiceLine(currency: String) throws -> InvoiceLine {
            if let unit {
                return try InvoiceLine(id: id, description: detail, quantity: quantity, unit: unit,
                                       unitRate: Money(exactText: rate, currency: currency))
            }
            return try InvoiceLine(id: id, description: detail, amount: Money(exactText: amount, currency: currency))
        }
    }

    private struct Fields: Equatable {
        var itemized = false
        var amount = ""
        var currency = "INR"
        var issued = Date.now
        var due: Date?
        var netDays = 30
        var lines = [DraftLine()]
        var seller = ""
        var billTo = ""
        var terms = ""
        var note = ""
        var logo: Data?
        var template: InvoiceTemplate = .classic
        var useGST = false
        var gst = GST()

        init(original: Invoice?, editing: Bool, proposedCycle: BillingCycle? = nil, defaults: GSTDefaults) {
            logo = original == nil ? defaults.logo : original?.details?.logo
            gst.supplier = defaults.gstin
            gst.sac = defaults.sac
            gst.lut = defaults.lut
            guard let original else {
                currency = defaults.currency
                seller = defaults.seller
                terms = defaults.terms
                return
            }
            if let existing = original.details?.gst {
                gst = existing
                useGST = true
            }
            currency = original.total.currency
            template = original.details?.template ?? .classic
            issued = original.issued
            due = original.due
            seller = original.details?.seller ?? ""
            billTo = original.details?.billTo ?? ""
            terms = original.details?.terms ?? ""
            note = original.details?.note ?? ""
            itemized = !original.lines.isEmpty
            if itemized {
                lines = original.lines.map {
                    DraftLine(id: editing ? $0.id : UUID(), detail: $0.description,
                              amount: $0.unit == nil ? $0.amount.decimalText : "", unit: $0.unit,
                              quantity: $0.quantity ?? "", rate: $0.unitRate?.decimalText ?? "")
                }
            } else {
                amount = original.total.decimalText
            }
        }

        mutating func applyDirectory(_ snapshot: LedgerSnapshot, projectID: UUID) {
            guard let project = snapshot.projects.first(where: { $0.id == projectID }),
                  let company = snapshot.companies.first(where: { $0.id == project.companyID }) else { return }
            billTo = company.details?.billingAddress ?? ""
            gst.recipient = company.details?.gstin ?? ""
            currency = project.details?.currency ?? company.details?.currency ?? currency
            terms = company.details?.terms ?? terms
            netDays = project.details?.dueDays ?? company.details?.dueDays ?? netDays
            if project.details?.billingType == "Hourly" {
                itemized = true
                let fallback = company.details?.currency == currency ? company.details?.hourlyRate : nil
                lines = [DraftLine(unit: .hours, rate: project.details?.hourlyRate ?? fallback ?? "")]
            }
        }

        func makeLines() throws -> [InvoiceLine] {
            try lines.map { try $0.invoiceLine(currency: currency) }
        }

        var details: InvoiceDetails {
            var tax = gst
            tax.supplier = tax.supplier.trimmingCharacters(in: .whitespaces).uppercased()
            tax.recipient = tax.isExport ? "" : tax.recipient.trimmingCharacters(in: .whitespaces).uppercased()
            if tax.isExport { tax.placeCode = "" }
            if tax.mode != .lut { tax.lut = "" }
            if !tax.hasRate { tax.rate = "" }
            return InvoiceDetails(seller: seller, billTo: billTo, terms: terms, note: note,
                                  gst: useGST ? tax : nil, logo: logo, template: template)
        }
    }

    init(snapshot: LedgerSnapshot, projectID: UUID, original: Invoice?, editing: Bool, proposedCycle: BillingCycle? = nil, defaults: GSTDefaults = .init(),
         saveDirectory: @escaping (DirectoryDraft) throws -> LedgerSnapshot,
         save: @escaping (Invoice) throws -> Void,
         showError: @escaping (any Error) -> Void) {
        _snapshot = State(initialValue: snapshot)
        self.saveDirectory = saveDirectory
        initialProject = projectID
        _projectID = State(initialValue: projectID)
        _invoiceID = State(initialValue: editing ? original?.id ?? UUID() : UUID())
        self.defaults = defaults
        var fields = Fields(original: original, editing: editing, defaults: defaults)
        if original == nil { fields.applyDirectory(snapshot, projectID: projectID) }
        _form = State(initialValue: fields)
        _initial = State(initialValue: fields)
        self.editing = editing
        self.billingCycle = editing ? original?.billingCycle : proposedCycle
        self.copying = original != nil && !editing
        self.save = save
        self.showError = showError
    }

    private func requestProject(_ id: UUID) {
        if form == initial { switchProject(id) } else { switchingTo = id }
    }

    // Wait for the child sheet to close before presenting the next step or a discard warning.
    private func finishSetupStep() {
        if let nextSetup {
            self.nextSetup = nil
            setup = nextSetup
        } else if let createdProject {
            self.createdProject = nil
            requestProject(createdProject)
        }
    }

    @ViewBuilder private func setupSheet(_ route: SetupRoute) -> some View {
        switch route {
        case .choose:
            let clientID = snapshot.projects.first(where: { $0.id == projectID })?.companyID
            ClientChooser(snapshot: snapshot, selected: clientID) { id in
                nextSetup = id.map { .project($0, .invoice) } ?? .client(.invoice)
                setup = nil
            }
        case .client:
            DirectoryEditor(draft: DirectoryDraft(parent: nil), snapshot: snapshot) { draft in
                let updated = try saveDirectory(draft)
                snapshot = updated
                if let client = updated.companies.last { nextSetup = .project(client.id, .invoice) }
            }
        case .project(let parent, _):
            DirectoryEditor(draft: DirectoryDraft(parent: parent), snapshot: snapshot) { draft in
                let updated = try saveDirectory(draft)
                snapshot = updated
                createdProject = updated.projects.last?.id
            }
        }
    }

    private func switchProject(_ id: UUID) {
        var replacement = Fields(original: nil, editing: false, defaults: defaults)
        replacement.applyDirectory(snapshot, projectID: id)
        form = replacement
        initial = replacement
        projectID = id
        switchingTo = nil
    }

    private var suggestedHourlyRate: String? {
        guard let project = snapshot.projects.first(where: { $0.id == projectID }) else { return nil }
        let client = snapshot.companies.first(where: { $0.id == project.companyID })?.details
        if let rate = project.details?.hourlyRate {
            return project.details?.currency == form.currency ? rate : nil
        }
        return client?.currency == form.currency ? client?.hourlyRate : nil
    }

    private var recentServices: [InvoiceLine] {
        var seen = Set<String>()
        var services = [InvoiceLine]()
        for invoice in snapshot.invoices.reversed() where invoice.projectID == projectID && invoice.total.currency == form.currency {
            for line in invoice.lines where seen.insert(line.description).inserted {
                services.append(line)
                if services.count == 12 { return services }
            }
        }
        return services
    }

    private func insert(_ line: DraftLine) {
        if let last = form.lines.last, last.detail.isEmpty && last.quantity.isEmpty && last.amount.isEmpty,
           (last.rate.isEmpty && last.unit == nil) || (form.lines.count == 1 && last == initial.lines.first) {
            form.lines.removeLast()
        }
        form.lines.append(line)
    }

    private var dueDate: Date {
        form.due ?? accounting.date(byAdding: .day, value: form.netDays, to: form.issued) ?? form.issued
    }

    private func validatedDraft() throws -> Invoice {
        guard let project = snapshot.projects.first(where: { $0.id == projectID }) else {
            throw InvoiceWorkspaceError.invalidProject
        }
        let lines = form.itemized ? try form.makeLines() : []
        var total = form.itemized ? try InvoiceLine.total(for: lines) : try Money(exactText: form.amount, currency: form.currency)
        if let gst = form.details.gst { total = try gst.validate(billTo: form.details.billTo, lines: lines) }
        // Editing text alone must not move historical dates to a different local midnight.
        let issue = editing && form.issued == initial.issued ? initial.issued : accounting.startOfDay(for: form.issued)
        let due = editing && dueDate == initial.due ? dueDate : accounting.startOfDay(for: dueDate)
        return try Invoice(id: invoiceID, companyID: project.companyID, projectID: project.id, total: total,
                           issued: issue, due: due, isDraft: true, lines: lines, details: form.details,
                           billingCycle: billingCycle)
    }

    private var guidance: String {
        if form.itemized {
            for (index, line) in form.lines.enumerated() {
                if line.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "Add a description to line \(index + 1)."
                }
                if (try? line.invoiceLine(currency: form.currency)) == nil {
                    if line.unit != nil {
                        return "Check line \(index + 1). Use a positive quantity and rate, a valid currency and fewer digits if needed."
                    }
                    return "Check line \(index + 1) for a positive amount and a valid currency code."
                }
            }
        } else if form.amount.isEmpty {
            return "Enter an amount to preview the draft."
        }
        do { _ = try validatedDraft() }
        catch let error as GSTError { return error.localizedDescription }
        catch LedgerError.invalidDates { return "Choose a due date on or after the invoice date." }
        catch LedgerError.invalidCurrency { return "Use a currency code such as INR or USD." }
        catch LedgerError.invalidMoney { return "Enter a positive amount such as 1250.50, without separators." }
        catch InvoiceLineError.inexactTotal { return "These line amounts cannot be added exactly." }
        catch { return "Check the project and amounts." }
        return ""
    }

    private var editorTitle: String {
        if editing { return "Edit draft" }
        if let billingCycle { return billingCycle.source == .retainer ? "Retainer draft" : "Recurring draft" }
        return copying ? "Duplicate invoice" : "New invoice"
    }

    var body: some View {
        let draft = try? validatedDraft()
        GeometryReader { geometry in
            let compact = geometry.size.width < 840
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    StudioSheetHeader(title: editorTitle,
                                      subtitle: "Draft · " + form.issued.accountingDate(accounting), showsDivider: false)
                    if compact {
                        Picker("Invoice view", selection: $showPreview) {
                            Text("Details").tag(false)
                            Text("Preview").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize().padding(.trailing, 20)
                    }
                }
                Divider()
                HStack(spacing: 0) {
                    if !compact || !showPreview {
                        Form { fields }.studioForm()
                            .frame(width: compact ? geometry.size.width : geometry.size.width * 0.53)
                    }
                    if !compact { Divider() }
                    if !compact || showPreview {
                        if let draft, let client = snapshot.companies.first(where: { $0.id == draft.companyID }),
                           let project = snapshot.projects.first(where: { $0.id == draft.projectID }) {
                            LiveInvoicePreview(invoice: draft, company: client, project: project, zone: accounting.timeZone).id(accounting.timeZone)
                        } else {
                            ContentUnavailableView("Draft preview", systemImage: "doc.text",
                                description: Text(guidance))
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                footer(draft)
            }
        }
        .studioSurface()
        .onChange(of: projectID, initial: true) { services = recentServices }
        .onChange(of: form.currency) { services = recentServices }
        .sheet(item: $setup, onDismiss: finishSetupStep, content: setupSheet)
        .interactiveDismissDisabled(form != initial || projectID != initialProject)
        .onAppear {
            guard copying, billingCycle == nil, !datedCopy else { return }
            datedCopy = true
            let interval = accounting.dateComponents([.day], from: accounting.startOfDay(for: form.issued),
                                                      to: accounting.startOfDay(for: dueDate)).day ?? 0
            form.issued = accounting.startOfDay(for: .now)
            form.due = accounting.date(byAdding: .day, value: interval, to: form.issued)
            initial = form
        }
        .confirmationDialog("Switch projects and discard the current draft entries?", isPresented: Binding(
            get: { switchingTo != nil }, set: { if !$0 { switchingTo = nil } }
        ), presenting: switchingTo) { id in
            Button("Discard Entries and Switch", role: .destructive) { switchProject(id) }
            Button("Keep Editing", role: .cancel) {}
        } message: { _ in
            Text("This resets charges, dates, tax and billing details for the new project.")
        }
        .frame(minWidth: 490, idealWidth: 990, maxWidth: 1440, minHeight: 420, idealHeight: 660, maxHeight: 1000)
    }

    @ViewBuilder private var fields: some View {
        Section("Invoice for") {
            let names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
            if !editing && !copying {
                InvoiceProjectPicker(projects: snapshot.projects, names: names, selection: projectID, choose: requestProject)
                HStack(spacing: 16) {
                    Button("New client…") { setup = .client(.invoice) }.buttonStyle(.studioLink)
                    Button("New project…") { setup = .choose(.invoice) }.buttonStyle(.studioLink)
                }
                Text("Clients and projects save separately from this invoice.").font(.callout).foregroundStyle(.secondary)
            } else if let project = snapshot.projects.first(where: { $0.id == projectID }) {
                Text((names[project.companyID] ?? "Client") + " · " + project.name)
            }
            Picker("PDF template", selection: $form.template) {
                ForEach(InvoiceTemplate.allCases, id: \.self) { template in
                    Text(template.rawValue.capitalized).tag(template)
                }
            }.pickerStyle(.segmented)
        }
        Section("Charges") {
            if let billingCycle {
                Text("Term length in months · \(billingCycle.months). Check dates and terms before saving.")
                    .foregroundStyle(.secondary)
            } else if copying {
                Text("Dates start today with the original payment interval. Review the terms. The new draft has no payments or invoice number.")
                    .foregroundStyle(.secondary)
            }
            TextField("Currency code", text: $form.currency)
            if form.currency != initial.currency && (!form.amount.isEmpty || form.lines.contains(where: { !$0.rate.isEmpty || !$0.amount.isEmpty })) {
                Text("Changing currency does not convert amounts. Check the rates and totals.")
                    .foregroundStyle(.secondary)
            }
            Toggle("Use line items", isOn: $form.itemized).disabled(form.useGST)
            if form.itemized {
                lineEditor
            } else {
                TextField("Amount (e.g. 1250.50)", text: $form.amount)
                if initial.itemized {
                    Text("Saving a single total removes the line items from this draft.")
                        .foregroundStyle(.secondary)
                }
            }
            TextField("Work description or note", text: $form.note, axis: .vertical).lineLimit(1...5)
        }
        Section("Indian GST") {
            Toggle("Apply GST rules for services", isOn: $form.useGST)
                .onChange(of: form.useGST) {
                    if form.useGST && !form.itemized {
                        form.itemized = true
                        if form.lines.count == 1 && form.lines[0].amount.isEmpty && form.lines[0].unit == nil {
                            form.lines[0].amount = form.amount
                            form.lines[0].detail = form.note
                        }
                    }
                }
            if form.useGST {
                GSTEditor(gst: $form.gst)
                if let subtotal = try? InvoiceLine.total(for: form.makeLines()),
                   let tax = try? form.gst.calculate(subtotal), form.gst.hasRate {
                    LabeledContent("GST added", value: subtotal.currency + " " + tax.tax.displayAmount)
                        .font(.headline).monospacedDigit()
                }
            }
        }
        Section("Payment schedule") {
            DatePicker("Invoice date", selection: $form.issued, displayedComponents: .date)
            Picker("Due after", selection: Binding(
                get: { form.due == nil ? form.netDays : -1 },
                set: { days in
                    if days == -1 {
                        form.due = dueDate
                    } else {
                        form.netDays = days
                        form.due = nil
                    }
                }
            )) {
                Text("Same day").tag(0)
                ForEach(Set([7, 15, 30, 45, 60, form.netDays]).filter { $0 > 0 }.sorted(), id: \.self) { days in Text("Net \(days)").tag(days) }
                Text("Custom date").tag(-1)
            }
            DatePicker("Due date", selection: Binding(get: { dueDate }, set: { form.due = $0 }),
                       displayedComponents: .date)
            TextField("Payment terms and instructions", text: $form.terms, axis: .vertical).lineLimit(1...5)
        }
        Section("Billing details") {
            TextField("Seller name and address", text: $form.seller, axis: .vertical).lineLimit(2...6)
            TextField(form.useGST ? "Client address including state or country" : "Client billing details (optional)", text: $form.billTo, axis: .vertical).lineLimit(2...6)
            if !form.details.isComplete {
                Text("You can save a draft now. Add seller details and payment terms before issuing a final invoice.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func footer(_ draft: Invoice?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if (billingCycle != nil || draft?.requiresFormat6 == true) && snapshot.storageVersion < 6 {
                Text("Saving upgrades this ledger to format 6. Older builds cannot open it. Keep a backup before saving.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if (form.useGST || form.logo != nil) && snapshot.storageVersion < 5 {
                Text("Saving GST details or an invoice logo upgrades this ledger to format 5. Keep a backup for older builds.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if snapshot.storageVersion < 3 {
                Text("Saving uses format 3. Older builds cannot open it. Save a private backup first if you need to return to an older build.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let draft {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Total").font(.callout).foregroundStyle(.secondary)
                        Text(draft.total.currency + " " + (draft.total.amount.exponent < -38 ? draft.total.decimalText : draft.total.amount.displayAmount))
                            .font(.system(size: 21, weight: .bold)).monospacedDigit()
                            .textSelection(.enabled).minimumScaleFactor(0.75).fixedSize(horizontal: false, vertical: true)
                            .help(draft.total.currency + " " + draft.total.decimalText)
                    }
                } else {
                    Text(guidance).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    if form != initial || projectID != initialProject { discarding = true } else { dismiss() }
                }.buttonStyle(.studioSecondary)
                .keyboardShortcut(.cancelAction)
                .confirmationDialog("Discard unsaved changes?", isPresented: $discarding) {
                    Button("Discard Changes", role: .destructive) { dismiss() }
                }
                Button(editing ? "Save Changes" : "Save Draft") {
                    guard let draft else { return }
                    do { try save(draft) } catch { showError(error) }
                }
                .buttonStyle(.studioPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(draft == nil || (editing && form == initial))
            }
        }.studioFooter()
    }

    @ViewBuilder
    private var lineEditor: some View {
        ForEach(Array(form.lines.enumerated()), id: \.element.id) { index, line in
            if let binding = bindingForLine(line.id) {
                TextField("Line \(index + 1) description", text: binding.detail, axis: .vertical).lineLimit(1...4)
                HStack {
                    Picker("Line \(index + 1) pricing", selection: binding.unit) {
                        Text("Fixed").tag(InvoiceUnit?.none)
                        ForEach(InvoiceUnit.allCases, id: \.self) { unit in
                            Text(unit.rawValue.capitalized).tag(Optional(unit))
                        }
                    }
                    if form.lines.count > 1 {
                        Button("Remove line \(index + 1)", systemImage: "minus.circle") {
                            form.lines.removeAll { $0.id == line.id }
                        }.buttonStyle(.studioIcon)
                        .labelStyle(.iconOnly).help("Remove line \(index + 1)")
                    }
                }
                if let unit = line.unit {
                    TextField(unit.rawValue.capitalized, text: binding.quantity, prompt: Text("e.g. 8.5"))
                        .accessibilityLabel("Line \(index + 1) \(unit.rawValue)")
                    TextField("Rate per \(unit.singular)", text: binding.rate, prompt: Text("e.g. 75"))
                        .accessibilityLabel("Line \(index + 1) rate")
                    if let item = try? line.invoiceLine(currency: form.currency) {
                        LabeledContent("Line \(index + 1) total", value: item.amount.currency + " " + item.amount.decimalText)
                            .monospacedDigit().fontWeight(.semibold)
                    }
                } else {
                    TextField("Line \(index + 1) amount", text: binding.amount)
                }
            }
        }
        HStack {
            Button("Add Line") { form.lines.append(DraftLine()) }.buttonStyle(.studioLink)
            if let rate = suggestedHourlyRate {
                Button("Add hours · " + form.currency + " " + rate) {
                    insert(DraftLine(unit: .hours, rate: rate))
                }.buttonStyle(.studioLink)
            }
        }
        if !services.isEmpty {
            Menu("Reuse a service from this project") {
                ForEach(services.indices, id: \.self) { index in
                    let service = services[index]
                    let amount = service.unitRate ?? service.amount
                    let suffix = service.unit.map { " / " + $0.singular } ?? ""
                    Button(service.description + " · " + amount.currency + " " + amount.decimalText + suffix) {
                        insert(DraftLine(detail: service.description,
                                         amount: service.unit == nil ? service.amount.decimalText : "",
                                         unit: service.unit, rate: service.unitRate?.decimalText ?? ""))
                    }
                }
            }
        }
        if let total = try? InvoiceLine.total(for: form.makeLines()) {
            LabeledContent(form.useGST ? "Service value" : "Invoice total", value: "\(total.currency) \(total.decimalText)")
                .font(.headline).monospacedDigit()
        }
    }

    private func bindingForLine(_ id: UUID) -> Binding<DraftLine>? {
        guard let line = form.lines.first(where: { $0.id == id }) else { return nil }
        return Binding {
            form.lines.first(where: { $0.id == id }) ?? line
        } set: { updated in
            if let index = form.lines.firstIndex(where: { $0.id == id }) {
                form.lines[index] = updated
            }
        }
    }
}
