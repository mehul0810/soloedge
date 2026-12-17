import LedgerCore
import SwiftUI

/// A single selection keeps long histories compact. A search deep link opens its detail immediately.
struct TransactionHistory<Record, ID: Hashable, Detail: View>: View {
    let title: String
    let records: [Record]
    let id: KeyPath<Record, ID>
    let match: ID?
    let summary: (Record) -> TransactionSummary
    @ViewBuilder let detail: (Record) -> Detail

    @State private var selected: ID?
    @State private var limit = 30

    var body: some View {
        Section {
            ForEach(records.prefix(limit), id: id) { item in
                let key = item[keyPath: id]
                let active = match == key || selected == key
                let row = summary(item)
                if match == key {
                    row
                        .background(InvoiceStudio.cobalt.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                } else {
                    Button { selected = active ? nil : key } label: {
                        row
                            .background(active ? InvoiceStudio.cobalt.opacity(0.11) : .clear,
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.studioRow)
                    .help(active ? "Hide details" : "Show details")
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .contextMenu {
                        Button(active ? "Hide Details" : "Show Details") { selected = active ? nil : key }
                    }
                }
                if active {
                    detail(item).id(key)
                }
            }
            if records.count > limit {
                Button("Show More (\(records.count - limit) remaining)") { limit += 30 }.buttonStyle(.studioLink)
            }
        } header: {
            HStack {
                Text(title).font(.system(size: 18, weight: .bold))
                Spacer()
                Text(records.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

struct TransactionSummary: View {
    @Environment(\.calendar) private var calendar
    let date: Date
    let title: String
    let subtitle: String
    let money: Money
    var status = ""

    var body: some View {
        HStack(spacing: 14) {
            Text(date.accountingDate(calendar))
                .foregroundStyle(.secondary)
                .frame(width: 102, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(subtitle).foregroundStyle(.secondary).font(.callout)
            }
            .lineLimit(1).truncationMode(.middle)
            .help(title + " · " + subtitle)
            Spacer(minLength: 4)
            if !status.isEmpty {
                TransactionBadge(text: status, tone: tone).fixedSize()
            }
            Text(money.currency + " " + money.amount.displayAmount)
                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                .multilineTextAlignment(.trailing).frame(minWidth: 116, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var tone: TransactionBadge.Tone {
        switch status {
        case "Bank deposit", "Matched": .complete
        case "Awaiting payout": .attention
        default: .neutral
        }
    }
}

struct TransactionBadge: View {
    enum Tone { case complete, attention, neutral }
    let text: String
    let tone: Tone
    @Environment(\.colorScheme) private var scheme

    private var ink: Color {
        switch tone {
        case .complete: scheme == .dark ? .mint : Color(red: 0, green: 0.38, blue: 0.25)
        case .attention: scheme == .dark ? .orange : Color(red: 0.62, green: 0.28, blue: 0)
        case .neutral: .secondary
        }
    }

    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium))
            .foregroundStyle(ink)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct TransactionSearch: View {
    @FocusState private var focused: Bool
    let prompt: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.studioIcon).foregroundStyle(.secondary)
                    .help("Clear search")
            }
        }.padding(.horizontal, 10).frame(minHeight: 34)
            .background(InvoiceStudio.paper, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: focused ? 2 : 1).allowsHitTesting(false))
    }
}
