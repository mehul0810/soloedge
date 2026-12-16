import CoreGraphics
import CoreText
import Foundation

public enum InvoicePDFError: Error, Equatable {
    case invoiceNotFound
    case missingClientDetails
    case renderingFailed
    case incompleteInvoice
}

/// Both exports read the saved invoice. Only internal previews include the ledger ID.
public enum InvoicePDF {
    public static func render(invoiceID: UUID, in snapshot: LedgerSnapshot, timeZone: TimeZone) throws -> Data {
        try document(invoiceID, in: snapshot, timeZone: timeZone, preview: true)
    }

    public static func renderFinal(invoiceID: UUID, in snapshot: LedgerSnapshot, timeZone: TimeZone) throws -> Data {
        try document(invoiceID, in: snapshot, timeZone: timeZone, preview: false)
    }

    public static func renderNote(invoiceID: UUID, note: GSTNote, in snapshot: LedgerSnapshot, timeZone: TimeZone) throws -> Data {
        try document(invoiceID, in: snapshot, timeZone: timeZone, preview: false, note: note)
    }

    private static func document(_ id: UUID, in snapshot: LedgerSnapshot, timeZone: TimeZone,
                                 preview: Bool, note: GSTNote? = nil) throws -> Data {
        guard let invoice = snapshot.invoices.first(where: { $0.id == id }) else {
            throw InvoicePDFError.invoiceNotFound
        }
        guard let company = snapshot.companies.first(where: { $0.id == invoice.companyID }),
              let project = snapshot.projects.first(where: { $0.id == invoice.projectID }) else {
            throw InvoicePDFError.missingClientDetails
        }
        let number = invoice.number?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard preview || (!invoice.isDraft && !number.isEmpty && invoice.details?.isComplete == true) else {
            throw InvoicePDFError.incompleteInvoice
        }

        if let note, !invoice.gstNotes.contains(note) { throw GSTError.adjustment }
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.calendar = Calendar(identifier: .gregorian)
        dates.timeZone = invoice.issuanceZone.flatMap(TimeZone.init(identifier:)) ?? timeZone
        dates.dateFormat = "yyyy-MM-dd"
        let issueDate = dates.string(from: invoice.issued)
        let dueDate = dates.string(from: invoice.due)
        if let note { dates.timeZone = TimeZone(identifier: note.issuanceZone) }
        let total = "\(invoice.total.currency) \(invoice.total.decimalText)"
        let logo = try invoice.details?.logo.map(InvoiceLogo.image)
        let template = invoice.details?.template ?? .classic
        let accent: CGColor
        switch template {
        case .classic: accent = CGColor(red: 0.02, green: 0.35, blue: 0.37, alpha: 1)
        case .navy: accent = CGColor(red: 0.08, green: 0.20, blue: 0.40, alpha: 1)
        case .graphite: accent = CGColor(gray: 0.24, alpha: 1)
        }
        let content = NSMutableAttributedString(string: "")
        func field(_ label: String, _ value: String, prominent: Bool = false) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            content.append(attributed(label + "\n", size: 10, bold: true, color: accent))
            content.append(attributed(trimmed + "\n\n", size: prominent ? 18 : 12, bold: prominent))
        }

        // Keep the complete public reference on every page, including long custom numbers.
        let heading = template == .navy ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0.12, alpha: 1)
        let reference = makeLine(note?.number ?? number, size: 14, bold: true, color: heading)
        let width = CGFloat(CTLineGetTypographicBounds(reference, nil, nil, nil))
        let scale = width > 245 ? 245 / width : 1
        field("From", invoice.details?.seller ?? "")
        field("Bill to", [company.name, invoice.details?.billTo ?? ""].joined(separator: "\n"))
        field("Project", project.name)
        if let note {
            field("Original invoice", "\(number) · \(issueDate)")
            field("Reason", note.reason)
        } else {
            for (index, line) in invoice.lines.enumerated() {
                let description = [line.description, line.calculation].compactMap { $0 }.joined(separator: "\n")
                field("Line \(index + 1)   ·   \(line.amount.currency) \(line.amount.decimalText)", description)
            }
        }
        if let gst = invoice.details?.gst {
            let base = try note?.subtotal ?? InvoiceLine.total(for: invoice.lines)
            let charges = try gst.calculate(base)
            field("Supplier GSTIN", gst.supplier)
            field("Recipient GSTIN", gst.recipient)
            field(gst.isExport ? "Destination" : "Place of supply", [gst.placeCode, gst.place].joined(separator: " "))
            field("SAC", gst.sac)
            field("Reverse charge", gst.mode == .reverse ? "Yes" : "No")
            if gst.mode == .lut {
                field("Supply meant for export under letter of undertaking without payment of integrated tax", gst.lut)
            } else if gst.mode == .export {
                field("Export", "Supply meant for export on payment of integrated tax")
            }
            field(gst.mode == .exempt ? "Exempt value" : "Service value", "\(base.currency) \(base.decimalText)")
            if gst.hasRate {
                if gst.split, let rate = Decimal(string: gst.rate, locale: Locale(identifier: "en_US_POSIX")) {
                    field("CGST \(rate / 2)%", "INR \(charges.central)")
                    field((gst.unionTerritory ? "UTGST " : "SGST ") + "\(rate / 2)%", "INR \(charges.state + charges.territory)")
                } else {
                    field("IGST \(gst.rate)%", "INR \(charges.integrated)")
                }
            }
            if let note { field(note.kind.rawValue + " total", "\(base.currency) \(charges.gross)", prominent: true) }
        }
        if note == nil {
            field("Invoice total", total, prominent: true)
            field("Payment terms", invoice.details?.terms ?? "")
            field("Notes", invoice.details?.note ?? "")
        }
        if preview {
            field("SoloEdge record reference", invoice.id.uuidString)
        }

        var paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let pdf = CGContext(consumer: consumer, mediaBox: &paper,
                                  [kCGPDFContextCreator: "SoloEdge"] as CFDictionary) else {
            throw InvoicePDFError.renderingFailed
        }
        let layout = CTFramesetterCreateWithAttributedString(content as CFAttributedString)
        let body = CGPath(rect: CGRect(x: 48, y: 70, width: paper.width - 96, height: paper.height - 220),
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
            let top = paper.height
            let right = paper.width - 48
            pdf.setFillColor(accent)
            switch template {
            case .classic:
                pdf.fill(CGRect(x: 48, y: top - 38, width: 40, height: 4))
            case .navy:
                pdf.fill(CGRect(x: 32, y: top - 83, width: paper.width - 64, height: 48))
            case .graphite:
                pdf.fill(CGRect(x: 48, y: top - 38, width: paper.width - 96, height: 2))
                pdf.fill(CGRect(x: 48, y: top - 42, width: paper.width - 96, height: 0.5))
            }
            let title = preview ? "Invoice preview" : note?.kind.rawValue ?? invoice.details?.gst?.title ?? "Invoice"
            draw(makeLine(title, size: 25, bold: true, color: heading, serif: template == .graphite),
                 at: CGPoint(x: 48, y: top - 72), in: pdf)
            if !number.isEmpty {
                pdf.saveGState()
                pdf.translateBy(x: right, y: top - 70)
                pdf.scaleBy(x: scale, y: scale)
                draw(reference, at: CGPoint(x: -width, y: 0), in: pdf)
                pdf.restoreGState()
            }
            if let logo {
                let ratio = min(105 / CGFloat(logo.width), 36 / CGFloat(logo.height))
                let w = ratio * CGFloat(logo.width), h = ratio * CGFloat(logo.height)
                pdf.draw(logo, in: CGRect(x: right - w, y: top - 121, width: w, height: h))
            }
            let caption = preview
                ? (invoice.isDraft ? "DRAFT — NOT ISSUED" : "RECORDED AS ISSUED — PREVIEW COPY")
                : note.map { "\($0.kind.rawValue) date   \(dates.string(from: $0.date))" } ?? "Payment due   \(dueDate)"
            draw(makeLine(caption, size: 11, bold: true, color: accent),
                 at: CGPoint(x: 48, y: top - 98), in: pdf)
            let timeline = preview ? "Invoice date   \(issueDate)      Due date   \(dueDate)" : "Invoice date   \(issueDate)"
            draw(makeLine(timeline, size: 11), at: CGPoint(x: 48, y: top - 116), in: pdf)
            pdf.setStrokeColor(CGColor(gray: 0.80, alpha: 1))
            for y in [top - 132, 58] {
                pdf.strokeLineSegments(between: [CGPoint(x: 48, y: y), CGPoint(x: right, y: y)])
            }
            CTFrameDraw(frame, pdf)
            draw(makeLine("Page \(page)", size: 10), at: CGPoint(x: 48, y: 38), in: pdf)
            pdf.endPDFPage()
            offset = visible.location + visible.length
            page += 1
        }
        pdf.closePDF()
        return bytes as Data
    }

    private static func attributed(_ text: String, size: CGFloat, bold: Bool,
                                   color: CGColor = CGColor(gray: 0.12, alpha: 1), serif: Bool = false) -> NSAttributedString {
        let family = serif ? "Times-Bold" : (bold ? "Helvetica-Bold" : "Helvetica")
        let font = CTFontCreateWithName(family as CFString, size, nil)
        return NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ])
    }

    private static func makeLine(_ text: String, size: CGFloat, bold: Bool = false,
                                 color: CGColor = CGColor(gray: 0.12, alpha: 1), serif: Bool = false) -> CTLine {
        CTLineCreateWithAttributedString(attributed(text, size: size, bold: bold, color: color, serif: serif))
    }

    private static func draw(_ line: CTLine, at point: CGPoint, in context: CGContext) {
        context.textMatrix = .identity
        context.textPosition = point
        CTLineDraw(line, context)
    }
}
