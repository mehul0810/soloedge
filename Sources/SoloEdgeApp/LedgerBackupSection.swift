import AppKit
import Foundation
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct LedgerBackupSection: View {
    let library: RecoveryLibrary
    let openCopy: (URL) throws -> Void
    let canSave: Bool
    let canRestore: Bool
    let save: (URL) throws -> Void
    let restore: (LedgerBackupPreview) throws -> Void

    @State private var candidates: [BackupCandidate] = []
    @State private var copies: [BackupCandidate] = []
    @State private var folder: URL?
    @State private var selected: URL?
    @State private var busy = false
    @State private var source: URL?
    @State private var choosingBackup = false
    @State private var reviewing = false
    @State private var preview: LedgerBackupPreview?
    @State private var notice: String?

    var body: some View {
        Section("Private ledger backup") {
            Text("A complete backup contains client and financial records, receipt files and prior corrections in readable JSON. It is not encrypted. Choose a private local location and do not share it as an AI summary.")
                .foregroundStyle(.secondary)
                .font(.footnote)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { backupActions }
                VStack(alignment: .leading, spacing: 10) { backupActions }
            }
            if busy { ProgressView("Checking private files…") }
            if let notice { Text(notice).textSelection(.enabled) }
            if let folder {
                Text("Files in \(folder.lastPathComponent) · sorted by modification date. Preview to validate each file.")
                    .foregroundStyle(.secondary)
                if candidates.isEmpty { Text("No .soloedge.json files found. Use Preview Backup File for renamed backups.") }
                ForEach(candidates) { item in
                    row(item, action: "Preview…") { check(item.url, scope: folder) }
                }
            }
        }
        .disabled(busy)
        .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): check(url, scope: url)
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { notice = "Could not select the backup." }
            }
        }
        Section("Recovered workspaces") {
            Text("Preview a backup above to create a separate editable copy beside the original ledger. Check its records and accounting time zone before continuing. Restarting returns to the original launch location.")
                .foregroundStyle(.secondary)
            Button("Refresh Copies", action: refresh).buttonStyle(.studioSecondary)
            ForEach(copies) { item in
                row(item, action: "Open Copy…") { selected = item.url }
            }
        }
        .disabled(busy)
        .onAppear { refresh() }
        .confirmationDialog("Switch to the recovered workspace?", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { url in
            Button("Open Copy") {
                do { try openCopy(url) }
                catch { notice = "Could not open this copy. Refresh the list or recover another backup." }
            }
        } message: { url in
            Text("\(url.lastPathComponent) will receive your edits for this session. The original ledger is unchanged. Unsaved form entries will be discarded.")
        }
        .sheet(isPresented: $reviewing, onDismiss: { preview = nil }) {
            if let preview { previewSheet(preview) }
        }
    }

    @ViewBuilder
    private var backupActions: some View {
        Button("Save New Private Backup…", action: saveBackup).buttonStyle(.studioSecondary).disabled(!canSave)
        Button("Preview Backup File…") { choosingBackup = true }.buttonStyle(.studioSecondary)
        Button("Browse Backup History…", action: browse).buttonStyle(.studioSecondary)
    }

    private func refresh() {
        do { copies = try library.copies() }
        catch { copies = []; notice = "Could not list recovered copies." }
    }

    private func row(_ item: BackupCandidate, action: String, perform: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(item.url.lastPathComponent).fontWeight(.semibold).textSelection(.enabled)
                Text("Modified \(item.modified.formatted()) · \(item.size.formatted()) bytes").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action, action: perform).buttonStyle(.studioSecondary)
        }.padding(.vertical, 4)
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = "Choose a local backup folder. Only .soloedge.json filenames, sizes and modification dates are listed."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                candidates = try await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try BackupCandidate.list(in: url)
                }.value
                folder = url
                notice = nil
            } catch {
                candidates = []
                folder = nil
                notice = "Could not read this folder. Choose a private local folder."
            }
        }
    }

    private func check(_ url: URL, scope: URL) {
        busy = true
        Task {
            defer { busy = false }
            do {
                preview = try await Task.detached {
                    let scoped = scope.startAccessingSecurityScopedResource()
                    defer { if scoped { scope.stopAccessingSecurityScopedResource() } }
                    return try BackupCandidate.preview(url)
                }.value
                source = url
                notice = nil
                reviewing = true
            } catch LedgerStorageError.backupTooLarge {
                notice = "This backup exceeds the 32 MiB limit."
            } catch LedgerStorageError.unsupportedVersion(let version) {
                notice = "Backup format \(version) is unsupported. The current ledger was not changed."
            } catch {
                notice = "Choose a readable, valid local backup file. Links cannot be previewed. The current ledger was not changed."
            }
        }
    }

    private func previewSheet(_ backup: LedgerBackupPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            StudioSheetHeader(title: "Review private backup", subtitle: "Format \(backup.version) · Unencrypted ledger")
            VStack(alignment: .leading, spacing: 12) {
                if let source {
                    Text(source.lastPathComponent).font(.headline).lineLimit(2).truncationMode(.middle)
                        .textSelection(.enabled).help(source.lastPathComponent)
                }
                Text("Records passed consistency checks. Verify who created this file before continuing.")
                    .foregroundStyle(.secondary)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    count("Companies", backup.companies)
                    count("Projects", backup.projects)
                    count("Invoices", backup.invoices)
                    count("Receipts", backup.receipts)
                    count("Payouts", backup.payouts)
                    count("Expenses", backup.expenses)
                    count("Attached receipts", backup.expenseReceipts)
                    count("Retainers", backup.retainers)
                    count("Corrections", backup.corrections)
                }
                Divider()
                Text("Recover a separate, unencrypted copy in the launch folder. Open it under Recovered workspaces. Existing ledgers stay untouched.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Close") { reviewing = false }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Recover Separate Copy") {
                        do {
                            let url = try library.recover(backup)
                            notice = "Recovered \(url.lastPathComponent). Open it under Recovered workspaces."
                            refresh()
                        } catch {
                            notice = "Could not create a separate copy. Check free space and folder permissions. Existing files were not replaced."
                        }
                        reviewing = false
                    }
                    .buttonStyle(.studioPrimary)
                    if canRestore {
                        Button("Restore to New Ledger") {
                            do {
                                try restore(backup)
                                notice = "Backup restored to the new ledger."
                            } catch {
                                notice = "Could not restore to a new ledger. Existing files were not overwritten."
                            }
                            reviewing = false
                        }.buttonStyle(.studioSecondary)
                    }
                }
            }.padding(.horizontal, 24).padding(.bottom, 20)
        }
        .frame(width: 620)
        .studioSurface()
    }

    private func count(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Text(value.formatted()).monospacedDigit().fontWeight(.semibold).frame(minWidth: 72, alignment: .trailing)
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
