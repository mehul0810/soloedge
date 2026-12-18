import LedgerCore
import SwiftUI

struct DirectoryDraft: Identifiable, Equatable {
    let id = UUID()
    let existing: UUID?
    let parent: UUID?
    var name: String
    var contact = ""
    var email = ""
    var phone = ""
    var address = ""
    var scope = ""
    var reference = ""
    var notes = ""

    var currency = ""
    var rate = ""
    var days = ""
    var country = ""
    var gstin = ""
    var terms = ""
    var classification = ""
    var archived = false
    var status = ""
    var billing = ""
    var budget = ""
    var start: Date?
    var end: Date?

    var clientDetails: ClientDetails {
        ClientDetails(contactName: contact, email: email, phone: phone, billingAddress: address,
                      currency: currency, hourlyRate: rate, dueDays: Int(days), gstin: gstin,
                      country: country, classification: classification, terms: terms, archived: archived)
    }

    var projectDetails: ProjectDetails {
        ProjectDetails(scope: scope, reference: reference, notes: notes, currency: currency, hourlyRate: rate,
                       dueDays: Int(days), status: status, billingType: billing, budget: budget,
                       startDate: start, endDate: end)
    }

    var issue: String? {
        if !days.isEmpty && Int(days) == nil { return "Enter a whole number of days." }
        return parent == nil ? clientDetails.validationIssue : projectDetails.validationIssue
    }

    init(existing: UUID? = nil, parent: UUID?, name: String = "",
         client: ClientDetails? = nil, project: ProjectDetails? = nil) {
        self.existing = existing
        self.parent = parent
        self.name = name
        contact = client?.contactName ?? ""
        email = client?.email ?? ""
        phone = client?.phone ?? ""
        address = client?.billingAddress ?? ""
        scope = project?.scope ?? ""
        reference = project?.reference ?? ""
        notes = project?.notes ?? ""
        currency = client?.currency ?? project?.currency ?? ""
        rate = client?.hourlyRate ?? project?.hourlyRate ?? ""
        days = (client?.dueDays ?? project?.dueDays).map { String($0) } ?? ""
        country = client?.country ?? ""
        gstin = client?.gstin ?? ""
        terms = client?.terms ?? ""
        classification = client?.classification ?? ""
        archived = client?.archived == true
        status = project?.status ?? ""
        billing = project?.billingType ?? ""
        budget = project?.budget ?? ""
        start = project?.startDate
        end = project?.endDate
    }

    func fields(in calendar: Calendar) -> [(String, String)] {
        var values: [(String, String)] = parent == nil
            ? [("Contact", contact), ("Email", email), ("Phone", phone), ("Billing address", address)]
            : [("Reference", reference), ("Scope", scope), ("Notes", notes)]
        if parent == nil {
            values += [("Type", classification), ("Country", country), ("GSTIN", gstin), ("Terms", terms)]
        } else {
            values += [("Status", status), ("Billing", billing), ("Budget", budget)]
            if let start { values.append(("Start", start.accountingDate(calendar))) }
            if let end { values.append(("End", end.accountingDate(calendar))) }
        }
        values += [("Currency", currency), ("Hourly rate", rate), ("Payment period (days)", days)]
        return values.filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

struct DirectoryEditor: View {
    @State var draft: DirectoryDraft
    let snapshot: LedgerSnapshot
    let save: (DirectoryDraft) throws -> Void
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false
    @State private var discard = false
    private let original: DirectoryDraft

    init(draft: DirectoryDraft, snapshot: LedgerSnapshot, save: @escaping (DirectoryDraft) throws -> Void) {
        _draft = State(initialValue: draft)
        original = draft
        self.snapshot = snapshot
        self.save = save
    }

    private var duplicate: Bool {
        guard draft.parent == nil else { return false }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = draft.clientDetails.email
        return snapshot.companies.contains { item in
            item.id != draft.existing && (item.name.localizedCaseInsensitiveCompare(name) == .orderedSame ||
                (!email.isEmpty && item.details?.email.localizedCaseInsensitiveCompare(email) == .orderedSame))
        }
    }

    private func choice(_ label: String, _ selection: Binding<String>, _ values: [String]) -> some View {
        Picker(label, selection: selection) {
            Text("Not set").tag("")
            ForEach(values, id: \.self) { Text($0).tag($0) }
        }
    }

    @ViewBuilder private func dateField(_ label: String, _ value: Binding<Date?>) -> some View {
        Toggle(label, isOn: Binding(get: { value.wrappedValue != nil },
                                   set: { value.wrappedValue = $0 ? calendar.startOfDay(for: .now) : nil }))
        if let date = Binding(value) {
            DatePicker(label, selection: date, displayedComponents: .date)
                .environment(\.timeZone, calendar.timeZone)
        }
    }

    private var preferences: some View {
        Section("Billing preferences") {
            TextField("Currency code", text: $draft.currency, prompt: Text("USD"))
            TextField("Hourly rate", text: $draft.rate)
            TextField("Due after (days)", text: $draft.days)
            if draft.parent == nil {
                TextField("Payment terms", text: $draft.terms, axis: .vertical)
            } else {
                choice("Billing type", $draft.billing, ["Hourly", "Fixed price", "Retainer"])
                TextField("Budget", text: $draft.budget)
            }
        }
    }

    var body: some View {
        let client = draft.parent == nil
        let title = draft.existing == nil ? (client ? "New client" : "New project") : "Edit details"
        VStack(spacing: 0) {
            StudioSheetHeader(title: title, subtitle: snapshot.companies.first { $0.id == draft.parent }?.name ?? "Client directory")
            Form {
                Section {
                    if draft.existing == nil {
                        TextField(client ? "Client name" : "Project name", text: $draft.name)
                    } else {
                        LabeledContent(client ? "Client" : "Project", value: draft.name)
                    }
                }
                Section("Optional details") {
                    if client {
                        TextField("Contact name", text: $draft.contact)
                        TextField("Email", text: $draft.email)
                        TextField("Phone", text: $draft.phone)
                        TextField("Billing address", text: $draft.address, axis: .vertical).lineLimit(2...5)
                    } else {
                        TextField("Reference", text: $draft.reference)
                        TextField("Scope", text: $draft.scope, axis: .vertical).lineLimit(2...5)
                        TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(3...6)
                    }
                }
                if client {
                    Section("Client") {
                        choice("Type", $draft.classification, ["Company", "Individual"])
                        TextField("Country", text: $draft.country)
                        TextField("GSTIN", text: $draft.gstin)
                        if draft.existing != nil { Toggle("Archive client", isOn: $draft.archived) }
                    }
                } else {
                    Section("Schedule") {
                        choice("Status", $draft.status, ["Planned", "Active", "Paused", "Completed"])
                        dateField("Start date", $draft.start)
                        dateField("End date", $draft.end)
                    }
                }
                preferences
                Text("Details are stored in this profile’s ledger and backups. Changes apply only to new invoices.")
                    .foregroundStyle(.secondary)
            }.studioForm()
            VStack(alignment: .leading, spacing: 10) {
                if let issue = draft.issue {
                    Text(issue).foregroundStyle(.red)
                } else if duplicate {
                    Text("Another client has this name or email. Check before saving.").foregroundStyle(.secondary)
                }
                if snapshot.storageVersion < 8 && (client ? draft.clientDetails.needsFormat8 : draft.projectDetails.needsFormat8) {
                    Text("Saving upgrades to format 8. Keep a backup first for older builds.").foregroundStyle(.secondary)
                } else if snapshot.storageVersion < 7 && !draft.fields(in: calendar).isEmpty {
                    Text("Saving details upgrades this ledger to format 7. Keep a backup first for older builds.")
                        .foregroundStyle(.secondary)
                }
                if failed {
                    Text("Couldn’t save. Check the ledger and available space. If another window changed the ledger, reopen it before retrying.")
                        .foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") {
                        if draft == original { dismiss() } else { discard = true }
                    }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                        .confirmationDialog("Discard unsaved changes?", isPresented: $discard) {
                            Button("Discard changes", role: .destructive) { dismiss() }
                            Button("Keep editing", role: .cancel) {}
                        }
                    Button("Save") {
                        do { try save(draft); dismiss() }
                        catch { failed = true }
                    }.buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction)
                        .disabled(draft.issue != nil || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }.studioFooter()
        }.frame(width: 520, height: 570).interactiveDismissDisabled(draft != original)
    }
}
