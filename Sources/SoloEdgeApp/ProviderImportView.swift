import Foundation
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct ProviderImportView: View {
    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    let snapshot: LedgerSnapshot
    let ledgerURL: URL
    let temporary: Bool
    let review: (PaymentImportPreview) -> Void

    @State private var provider = PaymentProvider.paypal
    @State private var account = ""
    @State private var credential = ""
    @State private var identifier = ""
    @State private var balance = ""
    @State private var currency = "USD"
    @State private var start = Date.now.addingTimeInterval(-7 * 86400)
    @State private var end = Date.now
    @State private var loading: Task<Void, Never>?
    @State private var notice: String?
    @State private var verified = false
    @State private var chooseCSV = false
    @State private var json = false
    @State private var mapping: MappedStatement?
    @State private var otherSources = Set<Int>()
    @State private var filter = MatchFilter.all
    @State private var query = ""
    private enum MatchFilter: String, CaseIterable {
        case all = "All", pending = "To match", selected = "Selected", flagged = "Check", recorded = "Recorded"
    }
    @State private var confirmFetch = false
    @State private var confirmForget = false
    @State private var results: (ProviderBatch, [ProviderBatch.Match])?
    @State private var titles = [UUID: String]()
    @State private var remaining = [UUID: Decimal]()
    @State private var selected: [Int: UUID] = [:]
    @State private var choosingRow: Row?
    @State private var search = ""
    @State private var live = false

    private struct Row: Identifiable { let id: Int }

    private var connection: ProviderConnection {
        ProviderConnection(ledgerURL: ledgerURL, provider: provider, account: account)
    }

    private var api: ProviderAPI {
        ProviderAPI(provider: provider, account: account, credential: credential,
                    identifier: identifier, balance: balance, currency: currency)
    }

    private var valid: Bool {
        ProviderSettings.valid(account) && !account.hasPrefix("ck_") && !account.hasPrefix("cs_")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSheetHeader(title: "Match platform payments",
                              subtitle: mapping != nil ? "Map statement columns" : results == nil ? "Select an account and payment source" : "Choose the invoice for each payment")
            VStack(alignment: .leading, spacing: 12) {
                if let mapping {
                    StatementMappingView(statement: mapping, provider: provider, account: account,
                                         back: { self.mapping = nil }) { batch in
                        try show(batch)
                        self.mapping = nil
                    }
                } else if let (batch, matches) = results {
                    matchList(batch, matches: matches)
                } else {
                    settings.disabled(loading != nil)
                }
                if let notice { Text(notice).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                Divider()
                HStack {
                    Button("Cancel") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                    if loading != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if let (batch, _) = results {
                        Button("Back") { resetPreview() }.buttonStyle(.studioSecondary)
                        Button(selected.count == 1 ? "Review 1 Payment" : "Review \(selected.count) Payments") { prepare(batch) }
                            .buttonStyle(.studioPrimary).disabled(selected.isEmpty || !verified)
                    }
                }
            }.padding(.horizontal, 22).padding(.bottom, 16)
        }
        .frame(width: 760, height: 560)
        .studioSurface()
        .onAppear { readLabel() }
        .onDisappear { loading?.cancel() }
        .onChange(of: provider) { account = ""; clearCredentials(); readLabel() }
        .onChange(of: account) { clearCredentials() }
        .onChange(of: live) { clearCredentials() }
        .onChange(of: selected) {
            verified = false
            notice = nil
            guard let batch = results?.0 else { return }
            do {
                remaining = try batch.remainingBalances(in: snapshot, selected: selected)
                results = (batch, try batch.matches(in: snapshot, zone: calendar.timeZone, selected: selected))
            } catch {
                remaining = [:]
                notice = "Check the assigned amounts. Clear an invalid selection to continue."
            }
        }
        .onChange(of: calendar.timeZone) { dismiss() }
        .confirmationDialog("Fetch from \(provider.rawValue) for \(account)?", isPresented: $confirmFetch) {
            Button("Fetch Payments") { fetch() }
        } message: {
            Text("Send the supplied credentials and report filters to https://\(api.host). Verify that the credentials belong to this account. No invoice data is sent and no funds will move.")
        }
        .confirmationDialog("Remove the saved \(provider.rawValue) login for \(account)?", isPresented: $confirmForget) {
            Button("Remove Login", role: .destructive) {
                do {
                    try connection.disconnect()
                    clearCredentials()
                    notice = "Removed from this Mac. Revoke the credential separately at the provider if needed."
                } catch { notice = "Couldn’t remove a login for this label." }
            }
        }
        .fileImporter(isPresented: $chooseCSV, allowedContentTypes: json ? [.json] : [.commaSeparatedText]) { result in
            do {
                let url = try result.get()
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let limit = json ? 4_194_304 : PaymentCSV.maxBytes
                let data = try file.read(upToCount: limit + 1) ?? Data()
                notice = nil
                if json {
                    try show(CommerceReports.decode(data, provider: provider, account: account))
                } else {
                    mapping = try MappedStatement(data)
                }
            } catch let error as CocoaError where error.code == .userCancelled {
            } catch let error as StatementMappingError { notice = error.localizedDescription }
            catch { notice = json ? "Check the JSON report, provider and payment fields. Use up to 4 MiB and 1,000 rows." : "Couldn’t read this CSV. Choose a readable UTF-8 file up to 1 MiB." }
        }
    }

    private var settings: some View {
        Form {
            Section {
                Picker("Platform", selection: $provider) {
                    ForEach(PaymentProvider.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.menu).controlSize(.large)
                TextField("Account label", text: $account, prompt: Text("e.g. Business"))
                Text("Use the same label every time for duplicate checks. Use 1–40 letters, numbers, spaces, dots, underscores or hyphens. Never enter credentials here.")
                    .font(.callout).foregroundStyle(.secondary)
                if !temporary && !provider.isCommerce {
                        Button("Save Preferred Label") {
                            do { try connection.saveLabel(); notice = "Saved this label for \(provider.rawValue) in this profile." }
                            catch { notice = "Couldn’t save the label. Check profile folder permissions." }
                        }.buttonStyle(.studioSecondary).disabled(!valid)
                    Picker("Source", selection: $live) {
                        Text("Local file").tag(false)
                        Text("Read from API").tag(true)
                    }.pickerStyle(.segmented).controlSize(.large)
                }
            }
            if live && !temporary && !provider.isCommerce {
                apiFields
            } else {
                Section("Statement CSV") {
                    if temporary { Text("Live connections are unavailable in temporary and recovered workspaces.") }
                    Text("Choose an export with column headers. Match columns and filter paid statuses on the next screen. Use a stable transaction ID, gross received and actual fees. Example headers")
                    Text(ProviderBatch.header).font(.body.monospaced()).textSelection(.enabled)
                    if provider == .paypal { Text("Use transaction ID followed by a colon and event code to match API references.") }
                    if provider == .stripe { Text("Use the balance transaction ID to match API references.") }
                    if provider.isCommerce {
                        Text("Use only live sales. Don’t record the same sale through both your storefront and its payment gateway.")
                    }
                    Button("Choose Statement CSV…") { json = false; chooseCSV = true }.buttonStyle(.studioPrimary).disabled(!valid)
                }
                if provider.isCommerce {
                    Section("API response file") {
                        commerceRules
                        Button("Choose JSON report…") { json = true; chooseCSV = true }.buttonStyle(.studioPrimary).disabled(!valid)
                    }
                }
            }
        }.studioForm()
    }

    @ViewBuilder private var commerceRules: some View {
        if provider == .woocommerce {
            Text("Use the WooCommerce orders array. Only paid, unrefunded live WooPayments orders with a transaction ID and verified same-currency fee metadata qualify. Use CSV for other gateways.")
        } else {
            Text("Use a single product’s Freemius payments response. Only live, native USD, EUR or GBP payments with zero VAT and a known gateway fee qualify. Platform revenue share is separate. Check refunds against the original report.")
        }
    }

    @ViewBuilder private var apiFields: some View {
        Section("Live account · " + api.host) {
            Text("SoloEdge only requests reports. Some provider keys can also move money. Use the least privileged credential available.")
                .font(.callout)
            switch provider {
            case .woocommerce, .freemius: EmptyView()
            case .paypal:
                SecureField("Transaction Search access token", text: $credential)
                Text("Use a current OAuth bearer token with reporting access. Refresh expired tokens at PayPal.")
            case .stripe:
                SecureField("Restricted live key", text: $credential)
                Text("Allow balance transaction reads only. Imports available charges and payments without currency conversion.")
            case .razorpay:
                TextField("Live key ID", text: $identifier)
                SecureField("Key secret", text: $credential)
                Text("Imports captured domestic INR payments with known fees and no refunds. Verify the creation date against settlement records.")
            case .wise:
                Text("Wise Business personal tokens cannot fetch balance statements for India. Use CSV there. Only fee-free deposits with an identified sender are eligible. Verify the sender before matching.")
                TextField("Profile ID", text: $identifier)
                TextField("Balance ID", text: $balance)
                TextField("Currency code", text: $currency)
                SecureField("Read-only token", text: $credential)
            }
            if provider.isCommerce {
                Text("Credentials stay in this session. No Keychain or backup copy is made.").foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("Load Login") { readLogin() }.buttonStyle(.studioSecondary)
                    Button("Save to Keychain") { saveLogin() }.buttonStyle(.studioSecondary).disabled(credential.isEmpty)
                    Button("Remove Login…") { confirmForget = true }.buttonStyle(.studioDestructive)
                }.disabled(!valid)
                Text("Keychain storage is optional and excluded from SoloEdge backups. Keep the exact label to load or remove this login.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        Section("Report range · up to 30 days") {
            DatePicker("From", selection: $start, in: ...Date.now)
            DatePicker("Through", selection: $end, in: ...Date.now)
            Text("Up to 1,000 report rows including exclusions, 4 MiB total. Shorten the range if the report exceeds either limit.")
            Button("Fetch Payments…") { confirmFetch = true }
                .buttonStyle(.studioPrimary)
                .disabled(!valid || credential.isEmpty || start >= end || end.timeIntervalSince(start) > 30 * 86400)
        }
    }

    private func matchList(_ batch: ProviderBatch, matches: [ProviderBatch.Match]) -> some View {
        VStack(alignment: .leading) {
            Text("\(batch.provider.rawValue) · \(batch.account) · Eligible \(batch.payments.count) · \(batch.skipped) excluded")
                .font(.headline)
            Text("Verify each payment with the provider. Excluded events can include refunds, payouts and currency conversions. Only select customer payments. Suggestions use a unique outstanding amount and currency.")
                .font(.callout)
            HStack {
                TransactionSearch(prompt: "Find reference or currency", query: $query)
                Picker("Show", selection: $filter) {
                    ForEach(MatchFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            let visible = batch.payments.indices.filter { index in
                let payment = batch.payments[index]
                guard query.isEmpty || payment.reference.localizedCaseInsensitiveContains(query) ||
                        payment.gross.currency.localizedCaseInsensitiveContains(query) else { return false }
                switch filter {
                case .all: return true
                case .pending: return selected[index] == nil && matches[index] != .recorded && matches[index] != .conflict
                case .selected: return selected[index] != nil
                case .flagged: return matches[index] == .conflict || otherSources.contains(index)
                case .recorded: return matches[index] == .recorded
                }
            }
            List(visible, id: \.self) { index in
                let item = batch.payments[index]
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.reference).font(.headline).textSelection(.enabled)
                        if otherSources.contains(index) {
                            Label("Same day and amount in another account", systemImage: "exclamationmark.triangle")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text("\(item.received.accountingDate(calendar)) · \(item.gross.currency) \(item.gross.decimalText) gross · \(item.fee?.decimalText ?? "0") fee")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let id = selected[index] {
                        Text(invoiceTitle(id)).lineLimit(1).fontWeight(.semibold).help(invoiceTitle(id))
                        Button("Clear") { selected[index] = nil }
                    } else {
                        switch matches[index] {
                        case .recorded: TransactionBadge(text: "Already recorded", tone: .neutral)
                        case .conflict: TransactionBadge(text: "Conflicting or reversed reference", tone: .attention)
                        case .suggested(let id):
                            if remaining[id] == item.gross.amount && !otherSources.contains(index) {
                                Button("Use " + invoiceTitle(id)) { selected[index] = id }.lineLimit(1)
                            }
                            Button(remaining[id] == item.gross.amount && !otherSources.contains(index) ? "Other…" : "Choose Invoice…") { search = ""; choosingRow = Row(id: index) }
                        case .unmatched:
                            Button("Choose Invoice…") { search = ""; choosingRow = Row(id: index) }
                        }
                    }
                }.buttonStyle(.studioLink).padding(8)
                    .background(selected[index] == nil ? Color.clear : InvoiceStudio.cobalt.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 8))
            }.listStyle(.plain).scrollContentBackground(.hidden)
            .overlay {
                if visible.isEmpty { ContentUnavailableView("No matching payments", systemImage: "magnifyingglass") }
            }
            Toggle("I checked all selections, including hidden rows, for refunds, transfers and duplicate sales.", isOn: $verified)
                .disabled(selected.isEmpty)
        }
        .sheet(item: $choosingRow) { row in
            let item = batch.payments[row.id]
            VStack(alignment: .leading, spacing: 12) {
                StudioSheetHeader(title: "Choose an issued invoice",
                                  subtitle: "\(item.gross.currency) \(item.gross.decimalText) · \(item.received.accountingDate(calendar))")
                VStack(alignment: .leading, spacing: 12) {
                    TransactionSearch(prompt: "Search by invoice, ID or client", query: $search)
                    let invoices = snapshot.invoices.filter {
                        !$0.isDraft && remaining[$0.id, default: 0] >= item.gross.amount && $0.total.currency == item.gross.currency && $0.issued <= item.received &&
                        (search.isEmpty || invoiceTitle($0.id).localizedCaseInsensitiveContains(search) ||
                            $0.id.uuidString.localizedCaseInsensitiveContains(search))
                    }
                    List(invoices, id: \.id) { invoice in
                        Button {
                            selected[row.id] = invoice.id
                            choosingRow = nil
                        } label: {
                            HStack {
                                Text(invoiceTitle(invoice.id)).fontWeight(.medium)
                                Spacer()
                                Text("Open · " + NSDecimalNumber(decimal: remaining[invoice.id, default: 0]).stringValue).monospacedDigit().fontWeight(.semibold)
                            }.padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.studioRow)
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .overlay {
                        if invoices.isEmpty {
                            Text(search.isEmpty ? "No eligible invoice has enough outstanding in this currency on that date." : "No matching invoices.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    Button("Cancel") { choosingRow = nil }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.bottom, 16)
            }.frame(width: 520, height: 420).studioSurface()
        }
    }

    private func invoiceTitle(_ id: UUID) -> String {
        titles[id] ?? id.uuidString
    }

    private func show(_ results: ProviderBatch) throws {
        guard !results.payments.isEmpty else {
            notice = "No eligible payments. \(results.skipped) records excluded. Check the selected dates and provider rules."
            return
        }
        let clients = Dictionary(uniqueKeysWithValues: snapshot.companies.map { ($0.id, $0.name) })
        titles = Dictionary(uniqueKeysWithValues: snapshot.invoices.map { invoice in
            let number = invoice.number ?? String(invoice.id.uuidString.prefix(8))
            return (invoice.id, number + " " + (clients[invoice.companyID] ?? ""))
        })
        remaining = try results.remainingBalances(in: snapshot)
        otherSources = results.otherSourceWarnings(in: snapshot, zone: calendar.timeZone)
        self.results = (results, try results.matches(in: snapshot, zone: calendar.timeZone))
        notice = nil
    }

    private func resetPreview() {
        results = nil
        titles.removeAll()
        remaining.removeAll()
        filter = .all
        query = ""
        otherSources.removeAll()
        verified = false
        selected = [:]
        notice = nil
    }

    private func prepare(_ batch: ProviderBatch) {
        guard verified, !selected.isEmpty else { return }
        do {
            let preview = try batch.preview(selected: selected, in: snapshot, zone: calendar.timeZone)
            if let invalid = preview.rows.first(where: { if case .invalid = $0.status { true } else { false } }),
               case .invalid(let reason) = invalid.status {
                notice = (invalid.receipt?.reference.externalID ?? "Payment \(invalid.id - 1)") + " · " + reason
            } else {
                review(preview)
            }
        } catch { notice = "The selected payments couldn’t be validated. Check the references and balances." }
    }

    private func fetch() {
        guard !temporary, loading == nil, !provider.isCommerce else { return }
        let client = api, from = start, through = end
        notice = nil
        loading = Task {
            defer { loading = nil }
            do {
                let result = try await client.fetch(from: from, through: through)
                try Task.checkCancellation()
                try show(result)
            } catch ProviderError.permission { notice = "Access denied. Check reporting permissions or use a statement CSV." }
            catch ProviderError.tooMany { notice = "The report may be incomplete. Choose a shorter range or import a statement CSV." }
            catch ProviderError.credentials { notice = "Check the credential and required account fields." }
            catch { notice = "Couldn’t verify a complete provider report. Check access and dates or use a statement CSV." }
        }
    }

    private func clearCredentials() {
        credential = ""
        identifier = ""
        balance = ""
        currency = "USD"
        notice = nil
    }

    private func readLabel() {
        guard !temporary, !provider.isCommerce else { return }
        do { account = try connection.preferredLabel() ?? "" }
        catch { notice = "Couldn’t load saved provider labels." }
    }

    private func saveLogin() {
        guard !temporary, !provider.isCommerce else { return }
        do {
            try connection.saveLogin(.init(credential: credential, identifier: identifier, balance: balance, currency: currency))
            notice = "Saved in this Mac’s Keychain."
        } catch { notice = "Couldn’t add this login. If it already exists, remove it before saving a replacement." }
    }

    private func readLogin() {
        guard !temporary, !provider.isCommerce else { return }
        do {
            let login = try connection.readLogin()
            credential = login.credential
            identifier = login.identifier
            balance = login.balance
            currency = login.currency
            notice = "Loaded the saved login for \(account). Verify the account before fetching."
        } catch { clearCredentials(); notice = "No accessible login for this label." }
    }
}
