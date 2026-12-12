import CoreGraphics
import CoreText
import Foundation

public enum InvoicePDFError: Error, Equatable {
    case invoiceNotFound
    case missingClientDetails
    case renderingFailed
}

/// A read-only preview of an invoice record. No payment instructions, external
/// invoice numbers, seller details, or line items are inferred from ledger data.
public enum InvoicePDF {
    public static func render(invoiceID: UUID, in snapshot: LedgerSnapshot, timeZone: TimeZone) throws -> Data {
        guard let invoice = snapshot.invoices.first(where: { $0.id == invoiceID }) else {
            throw InvoicePDFError.invoiceNotFound
        }
        guard let company = snapshot.companies.first(where: { $0.id == invoice.companyID }),
              let project = snapshot.projects.first(where: { $0.id == invoice.projectID }) else {
            throw InvoicePDFError.missingClientDetails
        }

        var paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &paper,
                                  [kCGPDFContextCreator: "SoloEdge"] as CFDictionary) else {
            throw InvoicePDFError.renderingFailed
        }

        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = Calendar(identifier: .gregorian)
        dates.timeZone = timeZone
        dates.dateFormat = "yyyy-MM-dd"
        let content = NSMutableAttributedString(string: "")
        func field(_ label: String, _ value: String) {
            content.append(attributed(label + "\n", size: 10, bold: true))
            content.append(attributed(value + "\n\n", size: 13))
        }
        field("Invoice amount", "\(invoice.total.currency) \(invoice.total.decimalText)")
        field("Invoice date", dates.string(from: invoice.issued))
        field("Due date", dates.string(from: invoice.due))
        field("SoloEdge record reference", invoice.id.uuidString)
        field("Client company", singleParagraph(company.name))
        field("Project", singleParagraph(project.name))
        for (index, line) in invoice.lines.enumerated() {
            field("Line \(index + 1) · \(line.amount.currency) \(line.amount.decimalText)",
                  singleParagraph(line.description))
        }
        let limitations = invoice.lines.isEmpty
            ? "This preview omits seller details, line items, and payment terms."
            : "This preview omits seller details and payment terms."
        content.append(attributed(limitations, size: 11))

        let layout = CTFramesetterCreateWithAttributedString(content as CFAttributedString)
        let body = CGPath(rect: CGRect(x: 48, y: 65, width: paper.width - 96, height: paper.height - 190),
                          transform: nil)
        var offset = 0
        var page = 1
        while offset < content.length {
            let frame = CTFramesetterCreateFrame(layout, CFRange(location: offset, length: 0), body, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else {
                pdf.closePDF()
                throw InvoicePDFError.renderingFailed
            }
            pdf.beginPDFPage(nil)
            draw("SOLOEDGE  /  INVOICE PREVIEW", at: CGPoint(x: 48, y: paper.height - 61),
                 in: pdf, size: 19, bold: true)
            let status = invoice.isDraft ? "DRAFT — NOT ISSUED" : "RECORDED AS ISSUED — PREVIEW COPY"
            draw(status, at: CGPoint(x: 48, y: paper.height - 88), in: pdf, size: 12, bold: true)
            pdf.setStrokeColor(CGColor(gray: 0.72, alpha: 1))
            pdf.strokeLineSegments(between: [CGPoint(x: 48, y: paper.height - 105),
                                             CGPoint(x: paper.width - 48, y: paper.height - 105)])
            CTFrameDraw(frame, pdf)
            draw("Page \(page)", at: CGPoint(x: 48, y: 40), in: pdf, size: 10)
            pdf.endPDFPage()
            offset = visible.location + visible.length
            page += 1
        }
        pdf.closePDF()
        return bytes as Data
    }

    private static func attributed(_ text: String, size: CGFloat, bold: Bool = false) -> NSAttributedString {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.1, alpha: 1)
        ])
    }

    private static func singleParagraph(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func draw(_ text: String, at point: CGPoint, in context: CGContext,
                             size: CGFloat, bold: Bool = false) {
        context.textMatrix = .identity
        context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(attributed(text, size: size, bold: bold)), context)
    }
}
