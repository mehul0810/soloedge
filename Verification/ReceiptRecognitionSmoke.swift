import AppKit
import LedgerCore

// Draw a deterministic fictional document in memory. No input file or profile is read.
@main
struct ReceiptRecognitionSmoke {
    @MainActor static func main() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 640, height: 520)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ExpenseError.invalidReceipt }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, text) in ["Example Software", "Date 16/12/2026", "GST 18.00", "TOTAL INR 118.00"].enumerated() {
            (text as NSString).draw(at: NSPoint(x: 40, y: 420 - index * 85),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        let receipt = try ExpenseReceipt(name: "example.pdf", data: data as Data)
        let calendar = AccountingCalendar.calendar(in: .gmt)
        let fields = try ReceiptScanner.read(receipt, calendar: calendar)
        guard fields.amount == "118", fields.includedGST == "18", fields.currency == "INR",
              fields.category == .software, fields.merchant == "Example Software",
              fields.date == calendar.date(from: DateComponents(year: 2026, month: 12, day: 16)) else {
            print("Recognized", fields)
            throw ExpenseError.invalidReceipt
        }
        print("PASS: Vision extracted fictional merchant, date, amount, currency, category and GST.")
    }
}
