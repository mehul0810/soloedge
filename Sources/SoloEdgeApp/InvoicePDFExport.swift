import AppKit
import LedgerCore
import UniformTypeIdentifiers

@MainActor
enum InvoicePDFExport {
    static func save(_ data: Data, filename: String, demoDirectory: URL?,
                     validate: @escaping () throws -> Void, onFailure: @escaping (String) -> Void) {
        let panel = NSSavePanel()
        panel.title = "Save Invoice PDF"
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = filename + ".pdf"
        panel.canCreateDirectories = true
        panel.message = "Choose a new filename. Existing files will be left unchanged."
        if let demoDirectory { panel.directoryURL = demoDirectory }
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            do {
                try validate()
                try data.write(to: destination, options: .withoutOverwriting)
            } catch LedgerStorageError.staleWorkspace {
                onFailure("The invoice is no longer active. Reopen SoloEdge before exporting.")
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                onFailure("A file already exists there. Choose a new PDF filename.")
            } catch {
                onFailure("Could not save the PDF. Choose a writable local folder and try again.")
            }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}
