import Foundation
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct PaymentImportSection: View {
    @Environment(\.calendar) private var accounting
    let snapshot: LedgerSnapshot
    let commit: (PaymentImportPreview, Bool) throws -> Int

    @State private var choosingFile = false
    @State private var preview: PaymentImportPreview?
    @State private var confirmed = false
    @State private var reviewing = false
    @State private var notice: String?

    var body: some View {
        Section("Import invoice payments") {
            Button("Preview Generic Payment CSV…") { choosingFile = true }
            Text("Match issued invoices by invoice ID. Nothing is added until you confirm the preview.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let notice { Text(notice) }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: PaymentCSV.maxBytes + 1) ?? Data()
                preview = try PaymentCSV.preview(data, in: snapshot, timeZone: accounting.timeZone)
                notice = nil
                confirmed = false
                reviewing = true
            } catch let error as CocoaError where error.code == .userCancelled {
                // Leaving the picker does not change the ledger.
            } catch {
                notice = message(for: error)
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: { preview = nil }) {
            if let preview {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Review invoice payments").font(.title2)
                    Text("\(preview.readyCount) new payments · \(preview.rows.count) CSV records")
                    if preview.hasErrors {
                        Text("Fix the invalid records in the CSV before importing. Nothing has been saved.")
                            .foregroundStyle(.red)
                    }
                    if !preview.possibleDuplicates.isEmpty {
                        Text("Possible duplicates match the invoice, date and amount of another payment. Remove repeated entries from the CSV or confirm they are separate payments.")
                        Toggle("I verified all flagged payments are distinct", isOn: $confirmed)
                    }
                    List(preview.rows) { row in
                        VStack(alignment: .leading) {
                            Text("Record \(row.id) · \(status(for: row.status))").bold()
                            if preview.possibleDuplicates.contains(row.id) {
                                Label("Possible duplicate", systemImage: "exclamationmark.triangle").bold()
                            }
                            if let receipt = row.receipt {
                                Text("\(receipt.reference.source.platform) · \(receipt.reference.source.account) · \(receipt.reference.externalID)")
                                Text("\(receipt.gross.currency) \(receipt.gross.decimalText) gross"
                                     + (receipt.fee.map { " · \($0.decimalText) fee" } ?? ""))
                                Text("Invoice \(receipt.invoiceID.uuidString) · \(receipt.receivedAt.accountingDate(accounting))")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { reviewing = false }.keyboardShortcut(.cancelAction)
                        Button("Import \(preview.readyCount) Payments") {
                            do {
                                let count = try commit(preview, confirmed)
                                notice = "Imported \(count) payments."
                            } catch {
                                notice = message(for: error)
                            }
                            reviewing = false
                        }
                        .disabled(preview.hasErrors || preview.readyCount == 0 || (!preview.possibleDuplicates.isEmpty && !confirmed))
                    }
                }
                .padding()
                .frame(minWidth: 620, minHeight: 460)
            }
        }
    }

    private func status(for status: PaymentImportPreview.Status) -> String {
        switch status {
        case .ready: "Ready"
        case .duplicate: "Already recorded; skip"
        case let .invalid(reason): reason
        }
    }

    private func message(for error: any Error) -> String {
        switch error {
        case PaymentCSVError.tooLarge: "Choose a CSV no larger than 1 MiB."
        case PaymentCSVError.tooManyRows: "Choose a CSV with at most 1,000 payment records."
        case PaymentCSVError.invalidEncoding: "Use a UTF-8 CSV."
        case PaymentCSVError.invalidHeader: "The header must be: \(PaymentCSV.header)"
        case PaymentCSVError.invalidCSV: "Check CSV quotes. Fields containing line breaks are not supported."
        case PaymentCSVError.stalePreview: "Payments changed after preview. Open the CSV again."
        case LedgerStorageError.staleWorkspace: "Another session changed the ledger. Reopen SoloEdge and preview the CSV again."
        case LedgerStorageError.writerBusy: "Another session is saving. Wait briefly and preview the CSV again."
        default: "The CSV could not be saved. No imported rows were written."
        }
    }
}
