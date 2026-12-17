import Foundation
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct PaymentImportSection: View {
    @Environment(\.calendar) private var accounting
    let snapshot: LedgerSnapshot
    let ledgerURL: URL
    let temporary: Bool
    let commit: (PaymentImportPreview, Bool) throws -> Int

    @State private var providers = false
    @State private var choosingFile = false
    private struct Review: Identifiable {
        let id = UUID()
        let plan: PaymentImportPreview
        let zone: TimeZone
    }

    @State private var pending: Review?
    @State private var reviewing: Review?
    @State private var confirmed = false
    @State private var notice: String?

    var body: some View {
        Section("Import invoice payments") {
            Button("Match Platform Payments…") { providers = true }.buttonStyle(.studioPrimary)
            Text("PayPal, Stripe, Razorpay, Wise, WooCommerce and Freemius · Review before importing.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Preview Generic Payment CSV…") { choosingFile = true }.buttonStyle(.studioSecondary)
            Text("Match issued invoices by invoice ID. Nothing is added until you confirm the preview.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let notice { Text(notice) }
        }
        .sheet(isPresented: $providers, onDismiss: {
            guard let pending else { return }
            self.pending = nil
            reviewing = pending
        }) {
            ProviderImportView(snapshot: snapshot, ledgerURL: ledgerURL, temporary: temporary) { plan in
                pending = Review(plan: plan, zone: accounting.timeZone)
                confirmed = false
                notice = nil
                providers = false
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: PaymentCSV.maxBytes + 1) ?? Data()
                let plan = try PaymentCSV.preview(data, in: snapshot, timeZone: accounting.timeZone)
                reviewing = Review(plan: plan, zone: accounting.timeZone)
                notice = nil
                confirmed = false
            } catch let error as CocoaError where error.code == .userCancelled {
                // Leaving the picker does not change the ledger.
            } catch {
                notice = message(for: error)
            }
        }
        .onChange(of: accounting.timeZone) {
            guard reviewing != nil || pending != nil else { return }
            pending = nil
            reviewing = nil
            notice = "The accounting time zone changed. Preview payments again to verify the dates."
        }
        .sheet(item: $reviewing) { review in
            let preview = review.plan
            VStack(alignment: .leading, spacing: 12) {
                StudioSheetHeader(title: "Review invoice payments",
                                  subtitle: "Ready to import · \(preview.readyCount) of \(preview.rows.count)")
                VStack(alignment: .leading, spacing: 12) {
                    if preview.hasErrors {
                        Text("Fix the invalid records before importing. Nothing has been saved.")
                            .foregroundStyle(.red)
                    }
                    if !preview.possibleDuplicates.isEmpty {
                        Text("Possible duplicates match the invoice, date and amount of another payment. Remove repeated entries or confirm they are separate payments.")
                        Toggle("I verified all flagged payments are distinct", isOn: $confirmed)
                    }
                    List(preview.rows) { row in
                        paymentRow(row, possibleDuplicate: preview.possibleDuplicates.contains(row.id))
                    }.listStyle(.plain).scrollContentBackground(.hidden)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Cancel") { reviewing = nil }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                        Button(preview.readyCount == 1 ? "Import 1 Payment" : "Import \(preview.readyCount) Payments") {
                            do {
                                guard review.zone == accounting.timeZone else { throw PaymentCSVError.stalePreview }
                                let count = try commit(preview, confirmed)
                                notice = count == 1 ? "Imported 1 payment." : "Imported \(count) payments."
                            } catch {
                                notice = message(for: error)
                            }
                            reviewing = nil
                        }
                        .buttonStyle(.studioPrimary)
                        .disabled(preview.hasErrors || preview.readyCount == 0 || (!preview.possibleDuplicates.isEmpty && !confirmed))
                    }
                }.padding(.horizontal, 22).padding(.bottom, 16)
            }
            .frame(width: 720, height: 530)
            .studioSurface()
        }
    }

    private func paymentRow(_ row: PaymentImportPreview.Row, possibleDuplicate: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Record \(row.id)").font(.headline)
                switch row.status {
                case .ready: TransactionBadge(text: "Ready", tone: .complete)
                case .duplicate: TransactionBadge(text: "Already recorded · Skip", tone: .neutral)
                case .invalid: TransactionBadge(text: "Invalid", tone: .attention)
                }
                if possibleDuplicate { TransactionBadge(text: "Possible duplicate", tone: .attention) }
                Spacer()
                if let receipt = row.receipt {
                    Text(receipt.gross.currency + " " + receipt.gross.decimalText)
                        .font(.system(size: 16, weight: .semibold)).monospacedDigit()
                }
            }
            if case .invalid(let reason) = row.status { Text(reason).foregroundStyle(.red) }
            if let receipt = row.receipt {
                Text("\(receipt.reference.source.platform) · \(receipt.reference.source.account) · \(receipt.reference.externalID)")
                Text("\(receipt.receivedAt.accountingDate(accounting)) · \(receipt.gross.decimalText) gross"
                     + (receipt.fee.map { " · \($0.decimalText) fee" } ?? ""))
                    .font(.callout).foregroundStyle(.secondary)
                Text("Invoice \(receipt.invoiceID.uuidString)").font(.callout).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6).textSelection(.enabled)
    }

    private func message(for error: any Error) -> String {
        switch error {
        case PaymentCSVError.tooLarge: "Choose a CSV no larger than 1 MiB."
        case PaymentCSVError.tooManyRows: "Choose a CSV with at most 1,000 payment records."
        case PaymentCSVError.invalidEncoding: "Use a UTF-8 CSV."
        case PaymentCSVError.invalidHeader: "The header must be: \(PaymentCSV.header)"
        case PaymentCSVError.invalidCSV: "Check CSV quotes. Fields containing line breaks are not supported."
        case PaymentCSVError.stalePreview: "Payments changed after preview. Preview payments again."
        case LedgerStorageError.staleWorkspace: "Another session changed the ledger. Reopen SoloEdge and preview payments again."
        case LedgerStorageError.writerBusy: "Another session is saving. Wait briefly and preview payments again."
        default: "The payments could not be saved. No imported rows were written."
        }
    }
}
