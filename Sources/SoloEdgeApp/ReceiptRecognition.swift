import CoreGraphics
import ImageIO
import LedgerCore
import Foundation
import Vision

enum ReceiptScanner {
    static func read(_ receipt: ExpenseReceipt, calendar: Calendar) throws -> ReceiptSuggestions {
        guard let image = image(receipt) else { throw ExpenseError.invalidReceipt }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let blocks = (request.results ?? []).prefix(500).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        // Vision often separates left-hand labels and right-aligned amounts.
        var rows: [[VNRecognizedTextObservation]] = []
        for block in blocks {
            if let first = rows.last?.first?.boundingBox,
               abs(first.midY - block.boundingBox.midY) < min(first.height, block.boundingBox.height) * 0.5 {
                rows[rows.count - 1].append(block)
            } else { rows.append([block]) }
        }
        let lines = rows.map { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
                .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        return ReceiptSuggestions(lines: lines, calendar: calendar)
    }

    private static func image(_ receipt: ExpenseReceipt) -> CGImage? {
        let data = receipt.data as CFData
        if receipt.name.lowercased().hasSuffix(".pdf") {
            guard let provider = CGDataProvider(data: data), let pdf = CGPDFDocument(provider),
                  let page = pdf.page(at: 1) else { return nil }
            let box = page.getBoxRect(.cropBox)
            guard box.width.isFinite, box.height.isFinite, box.width >= 1, box.height >= 1 else { return nil }
            let scale = 2200 / max(box.width, box.height)
            let rotated = page.rotationAngle % 180 != 0
            let width = Int((rotated ? box.height : box.width) * scale)
            let height = Int((rotated ? box.width : box.height) * scale)
            guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let target = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(target)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            return context.makeImage()
        }
        guard let source = CGImageSourceCreateWithData(data, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              height > 0, width > 0, width <= 80_000_000 / height else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2200
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
