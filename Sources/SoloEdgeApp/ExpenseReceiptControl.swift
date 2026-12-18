import AppKit
import ImageIO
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
        HStack {
            Button(file == nil ? "Attach Receipt…" : "Replace Receipt…") { choosing = true }
                .buttonStyle(.studioSecondary)
                .fileImporter(isPresented: $choosing, allowedContentTypes: [.pdf, .jpeg, .png]) { result in
                    attach { try read(result.get()) }
                }
            Button("Paste image") { attach { try pastedImage() } }.buttonStyle(.studioSecondary)
        }
        Text(file == nil ? "Drop one receipt file here" : "Drop one receipt here to replace the attachment")
            .frame(maxWidth: .infinity).padding(10)
            .background(Color.accentColor.opacity(targeted ? 0.17 : 0.05), in: RoundedRectangle(cornerRadius: 8))
            .dropDestination(for: URL.self) { urls, _ in
                attach {
                    guard urls.count == 1, let url = urls.first else { throw ExpenseError.invalidReceipt }
                    return try read(url)
                }
            } isTargeted: { targeted = $0 }
        if let error { Text(error).foregroundStyle(.red) }
        Text("PDF, JPEG or PNG up to 4 MiB. The entire file, including metadata, is copied into the local ledger and unencrypted backups. Corrections retain earlier copies. Encoded files count toward the 32 MiB ledger limit even after reversal.")
            .font(.callout).foregroundStyle(.secondary)
    }

    @State private var targeted = false

    @discardableResult private func attach(_ load: () throws -> ExpenseReceipt) -> Bool {
        do {
            file = try load()
            error = nil
            return true
        } catch let issue as CocoaError where issue.code == .userCancelled {
            return false
        } catch {
            self.error = "Choose one readable PDF, JPEG or PNG up to 4 MiB, or paste a smaller image. The attachment did not change."
            return false
        }
    }

    private func read(_ url: URL) throws -> ExpenseReceipt {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else {
            throw ExpenseError.invalidReceipt
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= ExpenseReceipt.limit else { throw ExpenseError.invalidReceipt }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: ExpenseReceipt.limit + 1) ?? Data()
        guard bytes.count == size else { throw ExpenseError.invalidReceipt }
        return try ExpenseReceipt(name: url.lastPathComponent, data: bytes)
    }

    private func pastedImage() throws -> ExpenseReceipt {
        let board = NSPasteboard.general
        if let data = board.data(forType: .png) {
            return try ExpenseReceipt(name: "Receipt.png", data: data)
        }
        if let data = board.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) {
            return try ExpenseReceipt(name: "Receipt.jpg", data: data)
        }
        guard let data = board.data(forType: .tiff), data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 8_000_000 / h,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ExpenseError.invalidReceipt
        }
        return try ExpenseReceipt(name: "Receipt.png", data: png)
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
