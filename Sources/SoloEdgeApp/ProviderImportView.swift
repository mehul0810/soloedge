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
    @State private var confirmFetch = false
    @State private var confirmForget = false
    @State private var results: (ProviderBatch, [ProviderBatch.Match])?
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

    private var valid: Bool { ProviderSettings.valid(account) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSheetHeader(title: "Match platform payments",
                              subtitle: results == nil ? "Select an account and payment source" : "Choose the invoice for each payment")
            VStack(alignment: .leading, spacing: 12) {
                if let (batch, matches) = results {
                    matchList(batch, matches: matches)
                } else {
                    settings.disabled(loading != nil)
                }
                if let notice { Text(notice).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                Divider()
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    if loading != nil { ProgressView().controlSize(.small) }
                    Spacer()
                    if let (batch, _) = results {
                        Button("Back") { resetPreview() }
                        Button("Review \(selected.count) Payments") { prepare(batch) }
                            .buttonStyle(StudioPrimary()).disabled(selected.isEmpty || !verified)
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
        .onChange(of: selected) { verified = false }
        .onChange(of: calendar.timeZone) { dismiss() }
        .confirmationDialog("Fetch from \(provider.rawValue) for \(account)?", isPresented: $confirmFetch) {
            Button("Fetch Payments") { fetch() }
        } message: {
            Text("Send the supplied credentials and report filters to \(api.host). Verify that the credentials belong to this account. No invoice data is sent and no funds will move.")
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
        .fileImporter(isPresented: $chooseCSV, allowedContentTypes: [.commaSeparatedText]) { result in
            do {
                let url = try result.get()
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: PaymentCSV.maxBytes + 1) ?? Data()
                try show(ProviderBatch.statement(data, provider: provider, account: account, zone: calendar.timeZone))
            } catch let error as CocoaError where error.code == .userCancelled {
            } catch { notice = "Check the five CSV columns, dates, gross amounts and fees. Use UTF-8, up to 1 MiB and 1,000 rows." }
        }
    }

    private var settings: some View {
        Form {
            Section {
                Picker("Platform", selection: $provider) {
                    ForEach(PaymentProvider.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented).controlSize(.large)
                TextField("Account label", text: $account, prompt: Text("e.g. Business"))
                Text("Use the same label every time for duplicate checks. Use 1–40 letters, numbers, spaces, dots, underscores or hyphens. Never enter credentials here.")
                    .font(.callout).foregroundStyle(.secondary)
                if !temporary {
                    Button("Save Preferred Label") {
                        do { try connection.saveLabel(); notice = "Saved this label for \(provider.rawValue) in this profile." }
                        catch { notice = "Couldn’t save the label. Check profile folder permissions." }
                    }.disabled(!valid)
                    Picker("Source", selection: $live) {
                        Text("Statement CSV").tag(false)
                        Text("Read from API").tag(true)
                    }.pickerStyle(.segmented).controlSize(.large)
                }
            }
            if live && !temporary {
                apiFields
            } else {
                Section("Statement CSV") {
                    if temporary { Text("Live connections are unavailable in temporary and recovered workspaces.") }
                    Text("Convert incoming payments to these columns. Use positive gross and fee amounts, an empty fee for none, a currency code and YYYY-MM-DD. Exclude payouts, transfers, refunds and conversions.")
                    Text(ProviderBatch.header).font(.body.monospaced()).textSelection(.enabled)
                    if provider == .paypal { Text("Use transaction ID followed by a colon and event code to match API references.") }
                    if provider == .stripe { Text("Use the balance transaction ID to match API references.") }
                    Button("Choose Statement CSV…") { chooseCSV = true }.buttonStyle(StudioPrimary()).disabled(!valid)
                }
            }
        }.studioForm()
    }

    @ViewBuilder private var apiFields: some View {
        Section("Live account · \(api.host)") {
            Text("SoloEdge only requests reports. Some provider keys can also move money. Use the least privileged credential available.")
                .font(.callout)
            switch provider {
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
            HStack {
                Button("Load Login") { readLogin() }
                Button("Save to Keychain") { saveLogin() }.disabled(credential.isEmpty)
                Button("Remove Login…") { confirmForget = true }
            }.disabled(!valid)
            Text("Keychain storage is optional and excluded from SoloEdge backups. Keep the exact label to load or remove this login.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Report range · up to 30 days") {
            DatePicker("From", selection: $start, in: ...Date.now)
            DatePicker("Through", selection: $end, in: ...Date.now)
            Button("Fetch Payments…") { confirmFetch = true }
                .buttonStyle(StudioPrimary())
                .disabled(!valid || credential.isEmpty || start >= end || end.timeIntervalSince(start) > 30 * 86400)
        }
    }

    private func matchList(_ batch: ProviderBatch, matches: [ProviderBatch.Match]) -> some View {
        VStack(alignment: .leading) {
            Text("\(batch.provider.rawValue) · \(batch.account) · \(batch.payments.count) candidates · \(batch.skipped) excluded")
                .font(.headline)
            Text("Verify each payment with the provider. Excluded events can include refunds, payouts and currency conversions. Only select customer payments. Suggestions use a unique outstanding amount and currency.")
                .font(.callout)
            List(batch.payments.indices, id: \.self) { index in
                let item = batch.payments[index]
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.reference).font(.headline).textSelection(.enabled)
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
                            Button("Use " + invoiceTitle(id)) { selected[index] = id }.lineLimit(1)
                            Button("Other…") { search = ""; choosingRow = Row(id: index) }
                        case .unmatched:
                            Button("Choose Invoice…") { search = ""; choosingRow = Row(id: index) }
                        }
                    }
                }.padding(8)
                    .background(selected[index] == nil ? Color.clear : InvoiceStudio.cobalt.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 8))
            }.listStyle(.plain).scrollContentBackground(.hidden)
            Toggle("I verified these customer payments against refunds, transfers and previous settlements.", isOn: $verified)
                .disabled(selected.isEmpty)
        }
        .sheet(item: $choosingRow) { row in
            let item = batch.payments[row.id]
            VStack(alignment: .leading, spacing: 12) {
                StudioSheetHeader(title: "Choose an issued invoice",
                                  subtitle: "\(item.gross.currency) \(item.gross.decimalText) · \(item.received.accountingDate(calendar))")
                VStack(alignment: .leading, spacing: 12) {
                    TransactionSearch(prompt: "Search by invoice number or ID", query: $search)
                    let invoices = snapshot.invoices.filter {
                        !$0.isDraft && $0.total.currency == item.gross.currency && $0.issued <= item.received &&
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
                                Text(NSDecimalNumber(decimal: invoice.adjustedAmount).stringValue).monospacedDigit().fontWeight(.semibold)
                            }.padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden)
                    .overlay {
                        if invoices.isEmpty {
                            Text(search.isEmpty ? "No issued invoice for this currency and date." : "No matching invoices.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    Button("Cancel") { choosingRow = nil }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.bottom, 16)
            }.frame(width: 520, height: 420).studioSurface()
        }
    }

    private func invoiceTitle(_ id: UUID) -> String {
        guard let invoice = snapshot.invoices.first(where: { $0.id == id }) else { return id.uuidString }
        let client = snapshot.companies.first { $0.id == invoice.companyID }?.name ?? ""
        return (invoice.number ?? String(id.uuidString.prefix(8))) + " " + client
    }

    private func show(_ results: ProviderBatch) throws {
        guard !results.payments.isEmpty else {
            notice = "No eligible payments. \(results.skipped) records excluded. Check the selected dates and provider rules."
            return
        }
        self.results = (results, try results.matches(in: snapshot, zone: calendar.timeZone))
        notice = nil
    }

    private func resetPreview() {
        results = nil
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
        guard !temporary, loading == nil else { return }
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
        guard !temporary else { return }
        do { account = try connection.preferredLabel() ?? "" }
        catch { notice = "Couldn’t load saved provider labels." }
    }

    private func saveLogin() {
        guard !temporary else { return }
        do {
            try connection.saveLogin(.init(credential: credential, identifier: identifier, balance: balance, currency: currency))
            notice = "Saved in this Mac’s Keychain."
        } catch { notice = "Couldn’t add this login. If it already exists, remove it before saving a replacement." }
    }

    private func readLogin() {
        guard !temporary else { return }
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
