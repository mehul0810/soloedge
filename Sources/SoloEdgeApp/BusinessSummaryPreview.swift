import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct BusinessSummaryPreview: View {
    let summary: BusinessSummaryDocument
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shareable Business Summary").font(.title2)
            Text("Review the aggregate amounts before sharing. SoloEdge does not send this to any AI tool or other service. Financial totals can still be sensitive.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(summary.text)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .border(.quaternary)
            if let notice { Text(notice) }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy JSON") {
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    let stored = clipboard.setString(summary.text, forType: .string)
                    notice = stored ? "Summary copied." : "The summary could not be copied."
                }
                Button("Save JSON…") { saving = true }
            }
        }
        .padding()
        .frame(minWidth: 640, minHeight: 480)
        .fileExporter(isPresented: $saving, document: summary, contentType: .json,
                      defaultFilename: "SoloEdge-business-summary") { result in
            switch result {
            case .success: notice = "Summary saved."
            case let .failure(error):
                if (error as? CocoaError)?.code != .userCancelled {
                    notice = "The summary could not be saved. The ledger was not changed."
                }
            }
        }
    }
}

struct BusinessSummaryDocument: FileDocument, Identifiable {
    static let readableContentTypes: [UTType] = [.json]
    let id = UUID()
    let data: Data
    var text: String { String(decoding: data, as: UTF8.self) }

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
