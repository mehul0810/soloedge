import AppKit
import Foundation
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct LedgerBackupSection: View {
    let canSave: Bool
    let canRestore: Bool
    let save: (URL) throws -> Void
    let restore: (LedgerBackupPreview) throws -> Void

    @State private var choosingBackup = false
    @State private var reviewing = false
    @State private var preview: LedgerBackupPreview?
    @State private var notice: String?

    var body: some View {
        Section("Private ledger backup") {
            Text("A complete backup contains client and financial records in readable JSON. It is not encrypted. Choose a private local location and do not share it as an AI summary.")
                .foregroundStyle(.secondary)
                .font(.footnote)
            Button("Save New Private Backup…", action: saveBackup)
                .disabled(!canSave)
            Button("Preview Backup File…") { choosingBackup = true }
            if let notice { Text(notice) }
        }
        .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let bytes = try file.read(upToCount: LedgerFileStore.backupLimitBytes + 1) ?? Data()
                preview = try LedgerFileStore.previewBackup(bytes)
                notice = nil
                reviewing = true
            } catch let error as CocoaError where error.code == .userCancelled {
                // The existing ledger is not involved in preview.
            } catch LedgerStorageError.backupTooLarge {
                notice = "This backup exceeds the 32 MiB limit."
            } catch LedgerStorageError.unsupportedVersion(let version) {
                notice = "Backup format \(version) is unsupported. The current ledger was not changed."
            } catch {
                notice = "The backup could not be read or contains invalid records. The current ledger was not changed."
            }
        }
        .sheet(isPresented: $reviewing, onDismiss: { preview = nil }) {
            if let preview { previewSheet(preview) }
        }
    }

    private func previewSheet(_ backup: LedgerBackupPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Private Backup").font(.title2)
            Text("Format \(backup.version). Record consistency checked; this does not verify who created the backup.")
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                count("Companies", backup.companies)
                count("Projects", backup.projects)
                count("Invoices", backup.invoices)
                count("Receipts", backup.receipts)
                count("Payouts", backup.payouts)
                count("Expenses", backup.expenses)
                count("Retainers", backup.retainers)
            }
            if !canRestore {
                Text("Restore is only available before a workspace has saved its first ledger. This ledger will not be overwritten.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Close") { reviewing = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Restore to New Ledger") {
                    do {
                        try restore(backup)
                        notice = "Backup restored to the new ledger."
                    } catch {
                        notice = "Could not restore to a new ledger. Existing files were not overwritten."
                    }
                    reviewing = false
                }
                .disabled(!canRestore)
            }
        }
        .padding()
        .frame(minWidth: 520)
    }

    private func count(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title)
            Text(value.formatted()).monospacedDigit()
        }
    }

    private func saveBackup() {
        let panel = NSSavePanel()
        panel.title = "Save New Private Backup"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "SoloEdge-private-backup.soloedge.json"
        panel.message = "Choose a new file in a private local folder. Existing files are never replaced."
        panel.canCreateDirectories = true
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try save(url)
                notice = "Private backup saved."
            } catch LedgerStorageError.destinationExists {
                notice = "A file already exists there. Choose a new backup filename."
            } catch LedgerStorageError.backupTooLarge {
                notice = "The ledger exceeds the 32 MiB backup limit."
            } catch {
                notice = "The backup could not be saved safely. Choose a writable local folder."
            }
        }
    }
}
