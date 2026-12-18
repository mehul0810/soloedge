import LedgerCore
import PDFKit
import SwiftUI

/// Render just the invoice being edited. No existing ledger, temporary file
/// or PDF export destination is needed for the preview.
struct LiveInvoicePreview: View {
    let invoice: Invoice
    let company: ClientCompany
    let project: ClientProject
    let zone: TimeZone
    var savedSnapshot: LedgerSnapshot? = nil

    @State private var document: PDFDocument?
    @State private var failed = false
    @State private var updating = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(invoice.isDraft ? "Draft preview" : "Invoice preview").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Text((invoice.details?.template ?? .classic).rawValue.capitalized + " template")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if updating {
                    ProgressView().controlSize(.small).accessibilityLabel("Updating preview")
                } else if let document {
                    Text(document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(.secondary.opacity(0.09), in: Capsule())
                }
            }.padding(.horizontal, 20).padding(.vertical, 14)
                .background(Color(nsColor: .textBackgroundColor))
            Divider()
            if let document {
                DraftPDFView(document: document)
                    .opacity(updating ? 0.45 : 1)
                    .allowsHitTesting(!updating)
            } else if failed {
                ContentUnavailableView("Preview unavailable", systemImage: "doc.text",
                    description: Text("Close the preview and try exporting the PDF."))
            } else {
                Spacer()
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: invoice) {
            updating = true
            failed = false
            do {
                try await Task.sleep(for: .milliseconds(240))
                let data = try await Task.detached(priority: .userInitiated) { [invoice, company, project, zone, savedSnapshot] in
                    let records = try savedSnapshot ?? LedgerSnapshot(invoices: [invoice], companies: [company], projects: [project])
                    return try InvoicePDF.render(invoiceID: invoice.id, in: records, timeZone: zone)
                }.value
                try Task.checkCancellation()
                document = PDFDocument(data: data)
                failed = document == nil
            } catch {
                guard !Task.isCancelled else { return }
                document = nil
                failed = true
            }
            updating = false
        }
    }
}

private struct DraftPDFView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.pageBreakMargins = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        view.backgroundColor = .windowBackgroundColor
        view.setAccessibilityLabel("Invoice preview")
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard view.document !== document else { return }
        let index = view.currentPage.flatMap { view.document?.index(for: $0) } ?? 0
        view.document = document
        view.autoScales = true
        if index > 0, document.pageCount > 0, let page = document.page(at: min(index, document.pageCount - 1)) {
            view.go(to: page)
        }
    }
}
