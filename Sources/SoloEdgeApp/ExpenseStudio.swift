import AppKit
import ImageIO
import LedgerCore
import SwiftUI

private extension Expense {
    var expenseLabel: String { memo ?? vendor ?? categoryName }

    var symbol: String {
        switch category {
        case .software: "laptopcomputer"
        case .hosting: "cloud"
        case .equipment: "desktopcomputer"
        case .office: "briefcase"
        case .contractors: "person.2"
        case .travel: "airplane"
        case .marketing: "megaphone"
        case .services: "wrench.and.screwdriver"
        default: "tag"
        }
    }
}

private func amountText(_ amount: Decimal, code: String) -> String {
    switch code {
    case "USD": "$" + amount.displayAmount
    case "INR": "₹" + amount.displayAmount
    case "EUR": "€" + amount.displayAmount
    case "GBP": "£" + amount.displayAmount
    default: amount.displayAmount
    }
}

struct ExpenseTotals: View {
    let items: [Expense]
    let code: String

    private func total(_ expenses: [Expense]) -> String {
        var sum = Decimal.zero
        for expense in expenses {
            var lhs = sum, rhs = expense.money.amount, result = Decimal.zero
            guard NSDecimalAdd(&result, &lhs, &rhs, .plain) == .noError,
                  result - sum == rhs, result - rhs == sum else { return "Unavailable" }
            sum = result
        }
        return amountText(sum, code: code)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.body)
            Text(value)
                .font(.system(size: 29, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.54).help(value).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        HStack(spacing: 16) {
            metric("Total expenses", total(items))
            Divider().frame(height: 54)
            metric("One-time", total(items.filter { $0.schedule == nil }))
            Divider().frame(height: 54)
            metric("Recurring", total(items.filter { $0.schedule != nil }))
        }
        .padding(.leading, 8).padding(.trailing, 14).padding(.vertical, 20)
    }
}

private struct AttachedBadge: View {
    var body: some View {
        Label("Attached", systemImage: "checkmark").font(.callout.weight(.medium))
            .foregroundStyle(Color(red: 0.01, green: 0.38, blue: 0.19))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color(red: 0.87, green: 0.98, blue: 0.91), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct ExpenseTable: View {
    @Environment(\.calendar) private var calendar
    let items: [Expense]
    let code: String
    let selected: UUID?
    @Binding var oldestFirst: Bool
    let select: (UUID) -> Void

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 660
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button("Date", systemImage: oldestFirst ? "arrow.up" : "arrow.down") {
                        oldestFirst.toggle()
                    }
                    .buttonStyle(.studioRow)
                    .accessibilityValue(oldestFirst ? "Oldest first" : "Newest first")
                    .frame(width: 92, alignment: .leading)
                    Text("Description").frame(maxWidth: .infinity, alignment: .leading)
                    if wide { Text("Category").frame(width: 127, alignment: .leading) }
                    Text("Receipt").frame(width: 92, alignment: .leading)
                    Text("Amount (\(code))").frame(width: 116, alignment: .trailing)
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 46)
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items, id: \.id) { expense in
                                row(expense, wide: wide).id(expense.id)
                            }
                        }
                    }
                    .onChange(of: selected, initial: true) { if let selected { scroll.scrollTo(selected) } }
                    .onMoveCommand { direction in
                        guard direction == .up || direction == .down else { return }
                        let index = items.firstIndex { $0.id == selected } ?? -1
                        let next = direction == .down ? index + 1 : index - 1
                        if items.indices.contains(next) { select(items[next].id) }
                    }
                }
            }
        }.padding(.trailing, 12)
    }

    private func row(_ expense: Expense, wide: Bool) -> some View {
        let active = expense.id == selected
        let cost = amountText(expense.money.amount, code: code)
        let date = expense.date.accountingDate(calendar)
        return Button { select(expense.id) } label: {
            HStack(spacing: 10) {
                Text(date).frame(width: 92, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(expense.expenseLabel).fontWeight(.semibold)
                    if !wide { Text(expense.categoryName).font(.callout).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(expense.expenseLabel)
                if wide {
                    HStack(spacing: 7) {
                        Image(systemName: expense.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(expense.categoryName)
                    }.frame(width: 127, alignment: .leading).help(expense.categoryName)
                }
                Group {
                    if expense.receiptID != nil { AttachedBadge() }
                    else { Text("—").foregroundStyle(.secondary) }
                }.frame(width: 92, alignment: .leading)
                Text(cost).fontWeight(.semibold).monospacedDigit()
                    .minimumScaleFactor(0.75).frame(width: 116, alignment: .trailing).help(code + " " + cost)
            }
            .lineLimit(1).padding(.horizontal, 10).frame(height: 50)
            .background(active ? Color.blue.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.studioRow)
        .overlay(alignment: .bottom) { if !active { Divider().padding(.horizontal, 9) } }
        .accessibilityLabel([date, expense.expenseLabel, expense.categoryName, code + " " + cost,
                             expense.receiptID == nil ? "No receipt" : "Receipt attached"].joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct ExpenseInspector: View {
    @Environment(\.calendar) private var calendar
    let expense: Expense
    let receipt: ExpenseReceipt?
    let project: String?
    let compact: Bool
    let close: () -> Void
    let correct: () -> Void
    let duplicate: () -> Void
    @State private var preview = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if compact {
                    Button("Back to expenses", systemImage: "chevron.left", action: close)
                        .buttonStyle(.studioLink).keyboardShortcut("[").padding(.bottom, 18)
                }
                Text(expense.expenseLabel)
                    .font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader).fixedSize(horizontal: false, vertical: true)
                Text(expense.date.accountingDate(calendar)).foregroundStyle(.secondary).padding(.top, 6).padding(.bottom, 12)
                if let vendor = expense.vendor { detail("Vendor", symbol: "storefront") { Text(vendor) } }
                if let project { detail("Project", symbol: "folder") { Text(project) } }
                detail("Category", symbol: expense.symbol) { Text(expense.categoryName) }
                detail("Amount", symbol: "cylinder") {
                    let code = expense.money.currency
                    Text(code + " " + amountText(expense.money.amount, code: code)).monospacedDigit()
                }
                if let tax = expense.includedGST {
                    detail("GST included", symbol: "percent") { Text("INR " + tax.amount.displayAmount) }
                }
                detail("Schedule", symbol: "calendar") {
                    if let plan = expense.schedule { Text(plan.cadence.label + (plan.stopped ? " · Stopped" : "")) }
                    else { Text("One-time") }
                }
                detail("Receipt", symbol: "paperclip") {
                    if receipt == nil { Text("None") } else { AttachedBadge() }
                }
                if let receipt {
                    Text(receipt.name).lineLimit(2).truncationMode(.middle).help(receipt.name)
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 15)
                    Button("View receipt") { preview = true }.keyboardShortcut(.space, modifiers: [])
                        .buttonStyle(.studioLink).padding(.vertical, 10)
                        .sheet(isPresented: $preview) { ExpenseAttachmentPreview(file: receipt) }
                    SaveReceiptButton(file: receipt)
                }
                Button("Duplicate expense…", action: duplicate)
                    .buttonStyle(.studioSecondary).keyboardShortcut("d")
                    .help("Copy details with today’s date, without the receipt or repeat schedule.")
                    .padding(.top, 16)
                Button("Correct or Reverse Expense…", action: correct)
                    .buttonStyle(.studioLink).padding(.vertical, 20)
            }
            .padding(.horizontal, 18).padding(.top, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detail<V: View>(_ label: String, symbol: String, @ViewBuilder value: () -> V) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                    .frame(width: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(label).foregroundStyle(.secondary)
                    value().font(.headline).textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 15)
            Divider()
        }
    }
}

/// Display only rasterized pages, in memory. No temporary receipt copy or active PDF links.
private struct ExpenseAttachmentPreview: View {
    let file: ExpenseReceipt
    @Environment(\.dismiss) private var dismiss
    @State private var page = 1
    @State private var pages = 1
    @State private var image: CGImage?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Receipt", subtitle: file.name)
                .lineLimit(1).truncationMode(.middle).help(file.name)
            if loading {
                Spacer()
                ProgressView("Loading receipt")
                Spacer()
            } else if let image {
                Image(image, scale: 1, label: Text("Receipt page \(page) of \(pages)"))
                    .resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            } else {
                ContentUnavailableView("Preview unavailable", systemImage: "doc",
                                       description: Text("Use Save Receipt Copy to open the original."))
            }
            HStack {
                if pages > 1 {
                    Button("Previous") { page -= 1 }.buttonStyle(.studioSecondary).disabled(page == 1 || loading)
                    Text("\(page) of \(pages)").monospacedDigit()
                    Button("Next") { page += 1 }.buttonStyle(.studioSecondary).disabled(page >= pages || loading)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.studioPrimary).keyboardShortcut(.cancelAction)
            }.studioFooter()
        }
        .studioSurface()
        .frame(minWidth: 400, idealWidth: 560, minHeight: 360, idealHeight: 590)
        .task(id: page) {
            loading = true
            let result = await Task.detached(priority: .userInitiated) { [file, page] in
                Self.render(file, page: page)
            }.value
            guard !Task.isCancelled else { return }
            image = result.image
            pages = result.count
            loading = false
        }
    }

    nonisolated private static func render(_ file: ExpenseReceipt, page: Int) -> (image: CGImage?, count: Int) {
        if (file.name as NSString).pathExtension.lowercased() == "pdf" {
            let bounds = CGRect(x: 0, y: 0, width: 1280, height: 1600)
            guard let provider = CGDataProvider(data: file.data as CFData),
                  let document = CGPDFDocument(provider),
                  let sheet = document.page(at: page),
                  let context = CGContext(data: nil, width: 1280, height: 1600, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return (nil, 1) }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(bounds)
            context.concatenate(sheet.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(sheet)
            return (context.makeImage(), document.numberOfPages)
        }
        guard let source = CGImageSourceCreateWithData(file.data as CFData, nil) else { return (nil, 1) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1600]
        return (CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary), 1)
    }
}
