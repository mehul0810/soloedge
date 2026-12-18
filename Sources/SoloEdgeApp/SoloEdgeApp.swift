import Foundation
import LedgerCore
import SwiftUI

private enum StudioAppearance: String {
    case light, dark, system
    var scheme: ColorScheme? {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: nil
        }
    }
}

@main
struct SoloEdgeApp: App {
    @State private var zone = TimeZone.current
    @State private var ready = false
    @AppStorage("studio.appearance") private var savedAppearance = StudioAppearance.light
    @State private var demoAppearance = StudioAppearance.light
    private var appearance: Binding<StudioAppearance> { demo ? $demoAppearance : $savedAppearance }
    @State private var backups = BackupController(temporary: CommandLine.arguments.count > 1)
    @State private var business = BusinessProfile()
    @AppStorage("report.startMonth") private var fiscalMonth = 4
    @State private var demoMonth = 4
    @State private var importRequest = 0
    @State private var businessDraft: BusinessProfile?
    @State private var active: (LocalProfiles.Profile, LedgerLaunchLocation)?
    private let demo = CommandLine.arguments.count > 1

    var body: some Scene {
        Window("SoloEdge", id: "workspace") {
            if let (profile, location) = active {
                WorkspaceView(profile: profile, location: location, business: $business, switchProfile: {
                    ready = false
                    businessDraft = nil
                    active = nil
                }, appearance: appearance, zone: $zone, ready: $ready, fiscalMonth: demo ? $demoMonth : $fiscalMonth)
                .id(profile)
                .environment(\.importRequest, importRequest)
                .environment(backups)
                .task(id: ready) {
                    guard ready, !demo else { return }
                    while !Task.isCancelled {
                        if backups.automatic {
                            await backups.run(root: profile.root(for: location),
                                settings: .current(zone: zone, month: fiscalMonth, temporary: false), manual: false)
                        }
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    }
                }
            } else {
                ProfileHome(testing: demo) { active = ($0, $1) }
                    .preferredColorScheme(appearance.wrappedValue.scheme)
            }
        }
        .defaultSize(width: 1220, height: 790)
        .commands { WorkspaceCommands() }

        Settings {
            SettingsNavigation { pane in
                if pane == .general {
                    VStack(spacing: 0) {
                        StudioSheetHeader(title: "General", subtitle: "Appearance, accounting dates and financial year")
                        Form {
                            Section("Workspace") {
                                Picker("Appearance", selection: appearance) {
                                    Text("Studio light").tag(StudioAppearance.light)
                                    Text("Dark").tag(StudioAppearance.dark)
                                    Text("Follow system").tag(StudioAppearance.system)
                                }.pickerStyle(.segmented).fixedSize()
                                Text(demo ? "Applies to this session." : "Saved on this Mac across profiles.").font(.callout).foregroundStyle(.secondary)
                            }
                            AccountingSettings(zone: $zone, demo: demo)
                            Section("Reports") {
                                Picker("Financial year", selection: demo ? $demoMonth : $fiscalMonth) {
                                    Text("April to March").tag(4)
                                    Text("January to December").tag(1)
                                }
                            }
                        }.studioForm()
                    }
                } else if pane == .about {
                    VStack(spacing: 12) {
                        StudioLogo()
                        Text("SoloEdge").font(.title.bold())
                        Text("Version " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development"))
                    }
                } else if let (profile, location) = active {
                    if pane.isBusiness {
                        BusinessSettings(pane: pane, draftCache: $businessDraft, profile: profile.title, directory: location.fileURL.deletingLastPathComponent(),
                                         saved: $business)
                    } else if pane == .backups {
                        VaultSettings(controller: backups, root: profile.root(for: location), temporary: demo,
                                      settings: .current(zone: zone, month: demo ? demoMonth : fiscalMonth, temporary: demo))
                    } else {
                        TransferLauncher(pane: pane) {
                            importRequest += 1
                            NSApp.windows.first { $0.identifier?.rawValue == "workspace" }?.makeKeyAndOrderFront(nil)
                        }
                    }
                }
            }.id(active?.0).frame(width: 865, height: 600).disabled(!ready)
                .studioSurface()
                .preferredColorScheme(appearance.wrappedValue.scheme)
        }
    }
}

private struct WorkspaceView: View {
    let profile: LocalProfiles.Profile
    let location: LedgerLaunchLocation
    @Environment(BackupController.self) private var backups
    @Environment(\.openSettings) private var openSettings
    @Binding var business: BusinessProfile
    let switchProfile: () -> Void
    @State private var confirmingSwitch = false
    @Binding var appearance: StudioAppearance
    @State private var page = WorkspacePage.overview
    @State private var searching = false
    @State private var palette = false
    @Environment(\.importRequest) private var importRequest
    @State private var setup: SetupRoute?
    @State private var nextSetup: SetupRoute?
    @State private var resumeInvoice = false
    @State private var showRenewals = false
    @State private var privateView = false
    @State private var recurring = false
    @State private var followUps = false
    @State private var paymentDrafts: [UUID: PaymentEntry] = [:]
    @State private var invoiceFilter = InvoiceFilter()
    @AppStorage("invoice.status") private var lastStatus = InvoiceFilter.Status.all
    @State private var draftProject: UUID?
    @State private var quickExpense: ExpenseEntry?
    private struct DraftRequest: Identifiable {
        let id = UUID()
        var original: Invoice?
        var editing = false
        var cycle: BillingCycle?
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
    @Binding var zone: TimeZone
    @Binding var ready: Bool
    @Binding var fiscalMonth: Int
    private var accounting: Calendar { AccountingCalendar.calendar(in: zone) }
    @State private var model: InvoiceWorkspace?
    private var demoMode: Bool { location.isDemo }
    @Environment(\.colorScheme) private var workspaceScheme
    @State private var companyID: UUID?
    @State private var projectID: UUID?
    @State private var failure: String?
    @State private var recovery: RecoveryLibrary?
    @State private var recoveredURL: URL?
    @State private var demoDirectory: URL?

    var body: some View {
        Group {
            if let snapshot = model?.snapshot {
                NavigationSplitView {
                    StudioSidebar(page: $page, profile: privateView ? "Hidden" : profile.title, change: { confirmingSwitch = true },
                                  settings: { openSettings() }, backupWarning: !privateView && backups.failed ? backups.status : nil)
                        .disabled(privateView)
                        .navigationSplitViewColumnWidth(min: 200, ideal: 222, max: 285)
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
                            OverviewView(snapshot: snapshot, navigate: navigate,
                                         anchor: $month, selection: $currency, openRecord: openRecord,
                                         fiscalMonth: fiscalMonth, actions: actions(snapshot), business: business,
                                         createProjectInvoice: { beginProject(snapshot, goal: .invoice) },
                                         drafts: {
                                             record = nil
                                             invoiceFilter = InvoiceFilter(status: .draft)
                                             page = .invoices
                                         }, renewals: { navigate(.expenses); showRenewals = true }) { due, end, code in
                                invoiceFilter = InvoiceFilter(cutoff: .init(due: due, end: end, currency: code))
                                record = nil
                                page = .invoices
                            }
                        } else if page == .clients || page == .projects {
                            DirectoryWorkspace(snapshot: snapshot, isClient: page == .clients,
                                company: $companyID, project: $projectID,
                                save: saveDirectory,
                                showProjects: { navigate(page == .clients ? .projects : .clients) },
                                showInvoices: {
                                    invoiceFilter = InvoiceFilter(project: projectID)
                                    page = .invoices
                                }, create: { startInvoice(snapshot) },
                                showRetainers: { navigate(.retainers) }, open: showInvoice)
                                .id(page).id(record?.title)
                        } else if page == .invoices {
                            InvoiceBrowser(snapshot: snapshot, fiscalMonth: fiscalMonth, filter: $invoiceFilter, focused: focusedInvoice,
                                           open: showInvoice, close: { record = nil },
                                           recurring: { recurring = true }, followUps: { followUps = true },
                                           create: { startInvoice(snapshot) }) {
                                content(snapshot)
                            }
                        } else {
                            if record?.receipt != nil || record?.payout != nil || record?.expense != nil {
                                HStack {
                                    Text("Showing one matching record").foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Show All") { record = nil }.buttonStyle(.studioLink)
                                }.padding(.horizontal).padding(.top, 12)
                            }
                            if page == .expenses || page == .reports {
                                content(snapshot)
                            } else {
                                workspaceHeading(snapshot)
                                Form { content(snapshot) }.studioForm()
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .padding(.trailing, 10).padding(.bottom, 10)
                            }
                        }
                    }
                    .studioSurface()
                    .opacity(privateView ? 0 : 1)
                    .accessibilityHidden(privateView)
                    .disabled(privateView)
                    .overlay {
                        if privateView {
                            VStack(spacing: 12) {
                                Image(systemName: "eye.slash").font(.largeTitle)
                                Text("Workspace hidden").font(.title2.bold())
                                Button("Show workspace") { privateView = false }.buttonStyle(.studioPrimary)
                            }
                        }
                    }
                    .navigationTitle("")
                    .toolbarBackground(Color.studioChrome(appearance.scheme ?? workspaceScheme), for: .windowToolbar)
                    .toolbarBackground(.visible, for: .windowToolbar)
                    .toolbar(id: "workspace") {
                        WorkspaceToolbar(actions: actions(snapshot), page: page, hidden: privateView)
                        ToolbarItem(id: "privacy") {
                            Button(privateView ? "Show workspace" : "Hide workspace",
                                   systemImage: privateView ? "eye" : "eye.slash") { privateView.toggle() }
                                .help(privateView ? "Show workspace" : "Hide workspace details for screen sharing")
                        }
                        ToolbarItem(id: "appearance") {
                            Menu {
                                Picker("Appearance", selection: $appearance) {
                                    Text("Studio light").tag(StudioAppearance.light)
                                    Text("Dark").tag(StudioAppearance.dark)
                                    Text("Follow system").tag(StudioAppearance.system)
                                }
                            } label: { Label("Appearance", systemImage: "circle.lefthalf.filled") }
                            .help("Change appearance")
                        }
                    }
                    .focusedSceneValue(\.workspaceActions, !privateView && setup == nil && draft == nil && correction == nil && quickExpense == nil && !searching && !palette && !recurring && !followUps ? actions(snapshot) : nil)
                }
                .preferredColorScheme(appearance.scheme)
                .tint(appearance == .light ? InvoiceStudio.cobalt : Color.accentColor)
                .id(recoveredURL)
                .onChange(of: page) {
                    if record?.page != page { record = nil }
                    if page != .invoices { invoiceFilter = InvoiceFilter() }
                    else if focusedInvoice == nil && invoiceFilter.cutoff == nil && invoiceFilter.project == nil && invoiceFilter.status == .all {
                        invoiceFilter.status = lastStatus
                    }
                }
                .onChange(of: companyID) {
                    let projects = snapshot.projects.filter { $0.companyID == companyID }
                    if !projects.contains(where: { $0.id == projectID }) {
                        projectID = projects.first?.id
                    }
                }
                .frame(minWidth: 800, minHeight: 530)
                .onChange(of: importRequest) { navigate(.transfers) }
                .sheet(item: $setup, onDismiss: finishSetup) { route in
                    setupView(route, snapshot)
                }
                .sheet(isPresented: $palette) { CommandPalette(actions: actions(snapshot)) }
                .sheet(isPresented: $followUps) { FollowUpSheet(snapshot: snapshot) }
                .sheet(isPresented: $recurring) {
                    BillingReview(snapshot: snapshot, business: business) { proposal in
                        recurring = false
                        draft = DraftRequest(original: proposal.draft, cycle: proposal.cycle)
                    }
                }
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
                .sheet(item: $quickExpense) { item in
                    ExpenseEditor(entry: item, snapshot: snapshot, upgrade: snapshot.storageVersion < 4, message: message) { value in
                        try saveExpense(value)
                        quickExpense = nil
                    }
                }
                .sheet(item: $draft) { request in
                    if let projectID = request.original?.projectID ?? draftProject ?? projectID {
                        draftEditor(snapshot, projectID: projectID, request: request)
                    }
                }
            } else if let failure {
                VStack(spacing: 0) {
                    StudioSheetHeader(title: "Could not open the ledger", subtitle: profile.title)
                    Form {
                        Section {
                            Label(failure, systemImage: "exclamationmark.triangle")
                            if demoMode { Text("Disposable demo workspace. Recovered copies are temporary.") }
                        }
                        Button("Back to Profiles", action: switchProfile).buttonStyle(.studioPrimary)
                        if let recovery { backupSection(recovery, canSave: false) }
                    }.studioForm()
                }
                .studioSurface()
                .preferredColorScheme(appearance.scheme)
                .frame(minWidth: 660, minHeight: 480)
            } else {
                ProgressView("Opening ledger")
            }
        }
        .confirmationDialog("Switch profiles?", isPresented: $confirmingSwitch) {
            Button("Switch Profile", action: switchProfile)
        } message: {
            Text("Saved records will stay in this profile. Unsaved entries will be discarded.")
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

    private func actions(_ snapshot: LedgerSnapshot) -> WorkspaceActions {
        WorkspaceActions(newInvoice: { startInvoice(snapshot) },
                         newExpense: startExpense,
                         newClient: { setup = .client(.client) },
                         newProject: { beginProject(snapshot) },
                         search: { searching = true }, palette: { palette = true },
                         recurring: { recurring = true }, followUps: { followUps = true }, navigate: navigate)
    }

    private func showInvoice(_ invoice: Invoice) {
        companyID = invoice.companyID
        projectID = invoice.projectID
        record = .init(page: .invoices, title: "Invoice", company: invoice.companyID,
                       project: invoice.projectID, invoice: invoice.id)
        page = .invoices
    }

    private func navigate(_ destination: WorkspacePage) {
        record = nil
        invoiceFilter = InvoiceFilter()
        page = destination
    }

    private func beginProject(_ snapshot: LedgerSnapshot, goal: SetupGoal = .project) {
        setup = snapshot.companies.isEmpty ? .client(goal) : .choose(goal)
    }

    private func finishSetup() {
        if let next = nextSetup {
            nextSetup = nil
            setup = next
        } else if resumeInvoice {
            resumeInvoice = false
            draftProject = projectID
            draft = DraftRequest()
        }
    }

    @ViewBuilder private func setupView(_ route: SetupRoute, _ snapshot: LedgerSnapshot) -> some View {
        switch route {
        case .choose(let goal):
            ClientChooser(snapshot: snapshot, selected: companyID) { id in
                nextSetup = id.map { .project($0, goal) } ?? .client(goal)
                setup = nil
            }
        case .client(let goal):
            DirectoryEditor(draft: DirectoryDraft(parent: nil), snapshot: snapshot) { value in
                try saveDirectory(value)
                if goal == .client { navigate(.clients) }
                else if let companyID { nextSetup = .project(companyID, goal) }
            }
        case let .project(parent, goal):
            DirectoryEditor(draft: DirectoryDraft(parent: parent), snapshot: snapshot) { value in
                try saveDirectory(value)
                companyID = parent
                if goal == .invoice { resumeInvoice = true }
                else { navigate(.projects) }
            }
        }
    }

    private func startInvoice(_ snapshot: LedgerSnapshot) {
        let archived = Set(snapshot.companies.filter { $0.details?.archived == true }.map(\.id))
        let eligible = snapshot.projects.filter { !archived.contains($0.companyID) && $0.details?.status != "Completed" }
        let contextual = page == .clients || page == .projects
        let available = eligible.filter { !contextual || companyID == nil || $0.companyID == companyID }
        guard let project = available.first(where: { $0.id == projectID }) ?? available.first else {
            beginProject(snapshot, goal: .invoice)
            return
        }
        draftProject = project.id
        draft = DraftRequest()
    }

    private func startExpense() {
        var entry = ExpenseEntry()
        entry.currency = business.currency
        quickExpense = entry
    }

    private func saveExpense(_ item: ExpenseEntry) throws {
        guard model != nil else { throw BillingError.invalidCorrection }
        try model?.recordExpense(amount: item.amount, currency: item.currency, date: item.date, memo: item.memo,
                                 category: item.category, cadence: item.cadence, receipt: item.receipt,
                                 repeating: item.previous, includedGST: item.includedGST.isEmpty ? nil :
                                     Money(exactText: item.includedGST, currency: "INR"),
                                 vendor: item.vendor, projectID: item.projectID)
        if page == .expenses { record = nil }
    }

    private func openRecord(_ result: RecordSearch.Result) {
        searching = false
        if let project = result.project, result.invoice != nil,
           model?.snapshot.projects.contains(where: { $0.id == project }) != true {
            failure = "This older invoice has no linked project. Its totals are available in Reports."
            return
        }
        if result.invoice != nil { invoiceFilter = InvoiceFilter() }
        if let id = result.company { companyID = id }
        if let id = result.project { projectID = id }
        record = result
        page = result.page
    }

    private func reviewCorrection(_ entry: LedgerEntry) {
        correction = CorrectionRequest(entry: entry)
    }

    @ViewBuilder
    private func workspaceHeading(_ snapshot: LedgerSnapshot) -> some View {
        switch page {
        case .retainers:
            StudioHeader(title: page.rawValue, subtitle: "Recurring terms and renewals") {
                Button("View projects") { page = .projects }.buttonStyle(.studioSecondary)
            }
        case .transfers:
            StudioHeader(title: page.rawValue, subtitle: "Payment imports and ledger recovery") {
                Button("Open Settings…") { openSettings() }.buttonStyle(.studioPrimary)
            }
        case .corrections:
            StudioHeader(title: page.rawValue, subtitle: "Corrections, replacements and reversals") {
                Button("Find a record") { searching = true }.buttonStyle(.studioPrimary)
            }
        default: EmptyView()
        }
    }

    @ViewBuilder
    private func content(_ snapshot: LedgerSnapshot) -> some View {
        switch page {
        case .overview: EmptyView()
        case .clients, .projects: EmptyView()
        case .invoices:
            invoiceList(snapshot)
        case .retainers:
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
                    Button("Set Up a Project") { page = snapshot.companies.isEmpty ? .clients : .projects }.buttonStyle(.studioPrimary)
                }
            }
            if let projectID {
                RetainerSection(correct: reviewCorrection, apply: { change in
                    guard model != nil else { throw BillingError.invalidCorrection }
                    try model?.applyRetainerChange(change)
                }, upgrade: snapshot.storageVersion < 3, retainers: snapshot.retainers.filter { $0.projectID == projectID }) {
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
        case .expenses:
            ExpenseSection(correct: reviewCorrection, snapshot: snapshot, matching: record?.expense,
                           message: message, save: saveExpense, fiscalMonth: fiscalMonth,
                           openRenewals: $showRenewals, addExpense: startExpense)
        case .reports:
            BusinessReportSection(snapshot: snapshot, anchorDate: $month, fiscalMonth: $fiscalMonth)
        case .transfers:
            Section("Workspace backup") {
                let file = recoveredURL ?? location.fileURL
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    let used = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary)
                    LabeledContent("Active ledger", value: used + " of 32 MiB")
                    ProgressView(value: min(1, Double(size) / Double(LedgerFileStore.backupLimitBytes)))
                        .accessibilityLabel("Ledger storage used")
                    if size > LedgerFileStore.backupLimitBytes * 4 / 5 {
                        Text("This ledger is nearly full. Back up now and keep large attachments outside the ledger. Reversing entries retains earlier receipts.")
                            .foregroundStyle(.orange)
                    }
                }
                Text("Choose Backup & Sync in Settings to protect all profiles with an encrypted backup.")
                    .font(.callout).foregroundStyle(.secondary)
                if !backups.status.isEmpty { Text(backups.status) }
            }
            PaymentImportSection(snapshot: snapshot, ledgerURL: recoveredURL ?? location.fileURL, temporary: location.isDemo || recoveredURL != nil) { preview, confirmed in
                guard model != nil else { throw PaymentCSVError.stalePreview }
                return try model?.commitPaymentImport(preview, confirmingPossibleDuplicates: confirmed) ?? 0
            }
            if let recovery { backupSection(recovery, canSave: !snapshot.isEmpty) }
        case .corrections:
            Section {
                Text("Open an invoice, payment, payout, expense or retainer to correct it. Changes update the original reporting periods. Reversed references stay reserved.")
                    .foregroundStyle(.secondary)
            }
            if record?.payout == nil, !snapshot.receipts.isEmpty {
                ReceiptHistory(correct: reviewCorrection, snapshot: snapshot, selection: record?.receipt)
            }
            if record?.receipt == nil, !snapshot.payouts.isEmpty || snapshot.receipts.contains(where: { $0.reference.source.kind == .intermediary && $0.net > 0 }) {
                PlatformSettlementSection(correct: reviewCorrection, snapshot: snapshot, matching: record?.payout) { source, reference, receipts, amount, currency, date in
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
            }
            CorrectionHistory(corrections: snapshot.corrections, attachments: snapshot.expenseReceipts)
        }
    }

    private func draftEditor(_ snapshot: LedgerSnapshot, projectID: UUID, request: DraftRequest) -> some View {
        InvoiceDraftSection(snapshot: snapshot, projectID: projectID, original: request.original,
                            editing: request.editing, proposedCycle: request.cycle, defaults: business.invoiceDefaults,
                            saveDirectory: { value in
                                try saveDirectory(value)
                                guard let updated = model?.snapshot else { throw InvoiceWorkspaceError.invalidProject }
                                return updated
                            }) { invoice in
            guard let details = invoice.details,
                  let saved = try model?.writeDraft(projectID: invoice.projectID, editing: request.editing ? invoice.id : nil,
                                                    total: invoice.total, lines: invoice.lines, issued: invoice.issued,
                                                    due: invoice.due, details: details, billingCycle: request.cycle)
            else { throw InvoiceWorkspaceError.invalidProject }
            self.projectID = saved.projectID
            companyID = saved.companyID
            invoiceFilter = InvoiceFilter()
            record = .init(page: .invoices, title: "Draft", invoice: saved.id)
            draft = nil
            page = .invoices
        } showError: { error in
            draftFailure = message(for: error)
        }
        .interactiveDismissDisabled()
        .alert("Could not save draft", isPresented: Binding(get: { draftFailure != nil },
                                                           set: { if !$0 { draftFailure = nil } })) {
            Button("OK") { draftFailure = nil }
        } message: { Text(draftFailure ?? "") }
    }

    @ViewBuilder
    private func invoiceList(_ snapshot: LedgerSnapshot) -> some View {
        if let invoice = snapshot.invoices.first(where: { $0.id == focusedInvoice }) {
            let receipts = snapshot.receipts.filter { $0.invoiceID == invoice.id }
            let received = receipts.reduce(Decimal.zero) { $0 + $1.gross.amount }
            if invoiceFilter.cutoff != nil {
                Text("Details show the latest balance, including payments after the selected date.").foregroundStyle(.secondary)
            }
            InvoiceSummary(company: snapshot.companies.first { $0.id == invoice.companyID }?.name ?? "Unlinked client",
                           project: snapshot.projects.first { $0.id == invoice.projectID }?.name ?? "Reporting only",
                           invoice: invoice, outstanding: invoice.adjustedAmount - received) {
                exportInvoice(invoice, from: snapshot, final: !invoice.isDraft && invoice.number != nil)
            }.listRowBackground(Color.clear)
            if invoice.details?.gst != nil && !invoice.isDraft {
                Section("GST") {
                    GSTNoteSection(invoice: invoice, snapshot: snapshot, validate: {
                        guard let model else { throw LedgerStorageError.staleWorkspace }
                        try model.requireActiveInvoice(invoice)
                    }) { note in
                        guard model != nil else { throw LedgerStorageError.staleWorkspace }
                        try model?.addGSTNote(invoiceID: invoice.id, note: note)
                    }.id(invoice.id)
                }
            }
            SavedInvoiceRow(entry: Binding(
                get: { paymentDrafts[invoice.id] ?? PaymentEntry() },
                set: { paymentDrafts[invoice.id] = $0 }
            ), invoice: invoice,
                            receipts: receipts, received: received,
                            suggestedNumber: business.nextNumber(in: snapshot),
                            exportPreview: { exportInvoice(invoice, from: snapshot) },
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

    private func backupSection(_ library: RecoveryLibrary, canSave: Bool) -> some View {
        LedgerBackupSection(library: library, openCopy: { url in
            let copy = try library.open(url)
            failure = nil
            model = copy
            ready = true
            paymentDrafts.removeAll()
            recoveredURL = url
            invoiceFilter = InvoiceFilter()
            draftProject = nil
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
            let store = try LedgerFileStore(fileURL: location.fileURL)
            do { business = try BusinessProfile.load(in: location.fileURL.deletingLastPathComponent()) }
            catch {
                business = BusinessProfile()
                failure = "Business settings couldn’t be read. Check Settings before creating invoices."
            }
            if !location.isDemo {
                zone = try AccountingCalendar.resolve(in: .soloEdgeAccounting, initial: .current)
            }
            demoDirectory = location.isDemo ? location.fileURL.deletingLastPathComponent() : nil
            recovery = RecoveryLibrary(location: location)
            model = try InvoiceWorkspace(store: store)
            ready = true
            companyID = model?.snapshot.companies.first?.id
            projectID = model?.snapshot.projects.first(where: { $0.companyID == companyID })?.id
        } catch {
            failure = CommandLine.arguments.count > 1
                ? "The demo workspace could not be opened safely. The regular ledger was not opened."
                : "Your records were not changed. Check that the SoloEdge data file is readable and supported."
        }
    }

    private func saveDirectory(_ draft: DirectoryDraft) throws {
        guard model != nil else { throw InvoiceWorkspaceError.invalidProject }
        if let parent = draft.parent {
            let details = draft.projectDetails
            if let id = draft.existing {
                try model?.updateProjectDetails(id: id, details: details)
            } else {
                projectID = try model?.addProject(name: draft.name, companyID: parent, details: details).id
            }
        } else {
            let details = draft.clientDetails
            if let id = draft.existing {
                try model?.updateCompanyDetails(id: id, details: details)
            } else {
                companyID = try model?.addCompany(name: draft.name, details: details).id
                projectID = nil
            }
        }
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
        case let tax as GSTError: tax.localizedDescription
        case ExpenseError.invalidTax: "Enter the GST included in this INR expense, below its total and with up to two decimals."
        case ExpenseError.invalidReceipt: "Choose a valid PDF, JPEG or PNG receipt."
        case ExpenseError.receiptTooLarge: "Choose a receipt up to 4 MiB."
        case ExpenseError.invalidSchedule, ExpenseError.staleOccurrence: "Review the latest occurrence in Expenses before continuing."
        case BillingError.invalidNumber: "Start with a letter or digit. Use up to 32 letters, digits, hyphens, underscores or slashes."
        case BillingError.duplicateNumber: "This invoice number is already issued or voided. Choose another number."
        case BillingError.incompleteInvoice: "Edit the draft and add seller details and payment terms."
        case BillingError.missingReason: "Enter a reason for the correction."
        case BillingError.paymentAttached: "Reverse this invoice’s payments in Activity History before voiding it."
        case BillingError.settledPayment: "Reverse the linked deposit in Activity History before correcting this payment."
        case BillingError.unchanged: "Change at least one value or choose Reverse entry."
        case BillingError.invalidCorrection: "The record or its history no longer matches. Reopen the ledger and review Activity History."
        case BillingError.reversedReference: "This reference was reversed. Review Activity History and use a new reference."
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

struct PaymentEntry {
    var amount = ""
    var reference = ""
    var receivedOn = Date.now
    var platform = ""
    var account = ""
    var platformReference = ""
    var gross = ""
    var fee = ""
    var date = Date.now
    var invoiceNumber: String?
}

private struct SavedInvoiceRow: View {
    @Binding var entry: PaymentEntry
    @Environment(\.calendar) private var accounting
    let invoice: Invoice
    let receipts: [ClientReceipt]
    let received: Decimal
    let suggestedNumber: String
    let exportPreview: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let correct: () -> Void
    let markIssued: (String) -> Void
    private var proposedNumber: String { entry.invoiceNumber ?? suggestedNumber }
    let recordPayment: (String, Date, String) -> Bool
    let recordPlatformReceipt: (String, String, String, String, String, Date) -> Bool
    @State private var confirmIssuing = false
    @State private var confirmPayment = false

    private func matchesPayment(_ text: String, on date: Date) -> Bool {
        guard let money = try? Money(exactText: text, currency: invoice.total.currency) else { return false }
        return receipts.contains { $0.gross == money && accounting.isDate($0.receivedAt, inSameDayAs: date) }
    }

    private func savePayment() {
        if recordPayment(entry.amount, accounting.startOfDay(for: entry.receivedOn), entry.reference) {
            entry.amount = ""
            entry.reference = ""
        }
    }

    private var outstanding: Decimal { invoice.adjustedAmount - received }

    var body: some View {
        if let details = invoice.details {
            Section("Billing") {
                if !details.seller.isEmpty { LabeledContent("From", value: details.seller) }
                if !details.billTo.isEmpty { LabeledContent("Bill to", value: details.billTo) }
                if !details.terms.isEmpty { LabeledContent("Payment terms", value: details.terms) }
                if !details.note.isEmpty { LabeledContent("Notes", value: details.note) }
            }
        }
        Section(invoice.isDraft ? "Draft actions" : "Document") {
            if !invoice.isDraft {
                LabeledContent("Invoice ID") {
                    Text(invoice.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            HStack {
                if !invoice.isDraft, invoice.number != nil {
                    Button("Export PDF Preview…", action: exportPreview).buttonStyle(.studioSecondary)
                }
                Button("Duplicate…", action: duplicate).buttonStyle(.studioSecondary).keyboardShortcut("d")
            }
            if invoice.isDraft {
                HStack {
                    Button("Edit Draft…", action: edit).buttonStyle(.studioSecondary)
                    Button("Discard Draft…", action: correct).buttonStyle(.studioDestructive)
                }
                if invoice.details?.isComplete == true {
                    TextField("Invoice number", text: Binding(get: { proposedNumber }, set: { entry.invoiceNumber = $0 })).textFieldStyle(.roundedBorder)
                    Button("Mark as Issued") { confirmIssuing = true }
                        .buttonStyle(.studioPrimary)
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
                } else {
                    Text("Legacy invoice without a number. Only a preview is available.").foregroundStyle(.secondary)
                }
                Button("Void or Replace Invoice…", action: correct).buttonStyle(.studioDestructive)
                    .disabled(!receipts.isEmpty || !invoice.gstNotes.isEmpty)
                if !receipts.isEmpty {
                    Text("Reverse attached payments in Activity History before voiding this invoice.").foregroundStyle(.secondary)
                }
            }
        }
        if !invoice.isDraft {
            Section("Payments") {
                LabeledContent("Received", value: invoice.total.currency + " " + received.displayAmount)
                if !receipts.isEmpty {
                    DisclosureGroup("Payment history (\(receipts.count))") {
                        ForEach(receipts.sorted { $0.receivedAt > $1.receivedAt }, id: \.reference) { receipt in
                            LabeledContent(receipt.receivedAt.accountingDate(accounting),
                                           value: receipt.gross.currency + " " + receipt.gross.amount.displayAmount)
                            Text(receipt.reference.source.platform + " · " + receipt.reference.externalID)
                                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
                LabeledContent("Outstanding", value: invoice.total.currency + " " + outstanding.displayAmount)
                if outstanding > 0 {
                    Text("Bank payment").font(.headline)
                    HStack {
                        TextField("Bank payment amount (\(invoice.total.currency))", text: $entry.amount)
                        Button("Use Balance") { entry.amount = outstanding.description }.buttonStyle(.studioLink)
                            .help("Fill the outstanding amount without recording a payment")
                    }
                    TextField("Bank reference (optional)", text: $entry.reference)
                    DatePicker("Received date", selection: $entry.receivedOn, displayedComponents: .date)
                    Button("Record Bank Payment") {
                        if matchesPayment(entry.amount, on: entry.receivedOn) {
                            confirmPayment = true
                        } else { savePayment() }
                    }
                    .buttonStyle(.studioPrimary)
                    .disabled(entry.amount.isEmpty)
                    .confirmationDialog("Another payment has this date and amount. Record a separate payment?",
                                        isPresented: $confirmPayment) {
                        Button("Record Separate Payment", action: savePayment)
                    }
                    PlatformReceiptForm(entry: $entry, currency: invoice.total.currency, isDuplicate: matchesPayment, save: recordPlatformReceipt)
                }
            }
        }
    }
}

extension Date {
    func accountingDate(_ calendar: Calendar) -> String {
        formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, calendar: calendar, timeZone: calendar.timeZone))
    }
}
