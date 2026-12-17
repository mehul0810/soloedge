import Foundation
import LedgerCore
import SwiftUI

struct InvoiceDraftSection: View {
    @Environment(\.calendar) private var accounting
    @Environment(\.dismiss) private var dismiss
    @State private var discarding = false
    @State private var form: Fields
    @State private var initial: Fields
    private let editing: Bool
    private let copying: Bool
    private let billingCycle: BillingCycle?
    private let snapshot: LedgerSnapshot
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
         save: @escaping (Invoice) throws -> Void,
         showError: @escaping (any Error) -> Void) {
        self.snapshot = snapshot
        initialProject = projectID
        _projectID = State(initialValue: projectID)
        _invoiceID = State(initialValue: editing ? original?.id ?? UUID() : UUID())
        let fields = Fields(original: original, editing: editing, defaults: defaults)
        _form = State(initialValue: fields)
        _initial = State(initialValue: fields)
        self.editing = editing
        self.billingCycle = editing ? original?.billingCycle : proposedCycle
        self.copying = original != nil && !editing
        self.save = save
        self.showError = showError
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
        .frame(minWidth: 490, idealWidth: 990, maxWidth: 1440, minHeight: 420, idealHeight: 660, maxHeight: 1000)
    }

    @ViewBuilder private var fields: some View {
        Section("Invoice for") {
            let names = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
            if !editing && !copying {
                Picker("Client and project", selection: $projectID) {
                    ForEach(snapshot.projects) { project in
                        Text((names[project.companyID] ?? "Client") + " · " + project.name).tag(project.id)
                    }
                }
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
                Text("Check the copied dates and terms. The new draft has no payments or invoice number.")
                    .foregroundStyle(.secondary)
            }
            TextField("Currency code", text: $form.currency)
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
                ForEach([7, 15, 30, 45, 60], id: \.self) { days in Text("Net \(days)").tag(days) }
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
            if (billingCycle != nil || draft?.requiresFormat6 == true) && !snapshot.requiresFormat6 {
                Text("Saving upgrades this ledger to format 6. Older builds cannot open it. Keep a backup before saving.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if (form.useGST || form.logo != nil) && !snapshot.requiresGSTFormat && !snapshot.requiresFormat6 {
                Text("Saving GST details or an invoice logo upgrades this ledger to format 5. Keep a backup for older builds.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !snapshot.requiresBillingFormat && !snapshot.requiresFormat6 {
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
        Button("Add Line") { form.lines.append(DraftLine()) }.buttonStyle(.studioLink)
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
