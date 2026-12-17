import AppKit
import LedgerCore
import SwiftUI
import UniformTypeIdentifiers

struct ExpenseReceiptControl: View {
    @Binding var file: ExpenseReceipt?
    @State private var choosing = false
    @State private var error: String?

    var body: some View {
        if let file {
            LabeledContent("Receipt", value: file.name)
            Button("Remove Attachment") { self.file = nil }.buttonStyle(.studioDestructive)
        }
        Button(file == nil ? "Attach Receipt…" : "Replace Receipt…") { choosing = true }.buttonStyle(.studioSecondary)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .jpeg, .png]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, let size = values.fileSize, size <= ExpenseReceipt.limit else {
                        throw ExpenseError.invalidReceipt
                    }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let bytes = try handle.read(upToCount: ExpenseReceipt.limit + 1) ?? Data()
                    guard bytes.count == size else { throw ExpenseError.invalidReceipt }
                    file = try ExpenseReceipt(name: url.lastPathComponent, data: bytes)
                    error = nil
                } catch let problem as CocoaError where problem.code == .userCancelled {
                    return
                } catch {
                    self.error = "Choose a readable PDF, JPEG or PNG up to 4 MiB. The selection did not change."
                }
            }
        if let error { Text(error).foregroundStyle(.red) }
        Text("PDF, JPEG or PNG up to 4 MiB. The entire file, including metadata, is copied into the local ledger and unencrypted backups. Corrections retain earlier copies. Encoded files count toward the 32 MiB ledger limit even after reversal.")
            .font(.callout).foregroundStyle(.secondary)
    }
}

struct SaveReceiptButton: View {
    let file: ExpenseReceipt
    @State private var notice: String?

    var body: some View {
        Button("Save Receipt Copy…") {
            let panel = NSSavePanel()
            panel.title = "Save Expense Receipt"
            panel.message = "Choose a private local folder and a new filename."
            panel.nameFieldStringValue = file.name
            if let type = UTType(filenameExtension: (file.name as NSString).pathExtension) {
                panel.allowedContentTypes = [type]
            }
            notice = nil
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    try LedgerFileStore.exportReceipt(file, to: url)
                    notice = "Receipt copy saved."
                } catch {
                    notice = "Choose a new filename with the same extension in a writable folder."
                }
            }
        }.buttonStyle(.studioSecondary)
        if let notice { Text(notice).foregroundStyle(.secondary) }
    }
}

struct CategoryPicker: View {
    @Binding var category: ExpenseCategory?

    var body: some View {
        Picker("Category", selection: $category) {
            Text("Uncategorized").tag(nil as ExpenseCategory?)
            ForEach(ExpenseCategory.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
        }
    }
}
