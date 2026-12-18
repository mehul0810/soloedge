import SwiftUI

enum PreferencePane: String, CaseIterable, Identifiable {
    case general = "General", business = "Business profile", invoices = "Invoicing", taxes = "Taxes"
    case integrations = "Integrations", backups = "Backup & Sync", data = "Data management", about = "About"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .business: "building.2"
        case .invoices: "doc.text"
        case .taxes: "percent"
        case .integrations: "link"
        case .backups: "externaldrive"
        case .data: "tray.full"
        case .about: "info.circle"
        }
    }
    var keywords: String {
        switch self {
        case .general: "appearance dark light calendar time zone fiscal year"
        case .business: "name address logo"
        case .invoices: "series prefix numbering currency payment terms"
        case .taxes: "GST GSTIN PAN LUT SAC"
        case .integrations: "provider import payments Wise PayPal"
        case .backups: "vault cloud recovery folder key schedule"
        case .data: "CSV import export restore"
        case .about: "version"
        }
    }
    var isBusiness: Bool { self == .business || self == .invoices || self == .taxes }
}

struct SettingsNavigation<Content: View>: View {
    @State private var query = ""
    @State private var pane = PreferencePane.general
    @ViewBuilder let content: (PreferencePane) -> Content

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                TextField("Find a setting", text: $query).textFieldStyle(.roundedBorder).padding(12)
                let matches = PreferencePane.allCases.filter {
                    query.isEmpty || ($0.rawValue + " " + $0.keywords).localizedCaseInsensitiveContains(query)
                }
                List(matches, selection: $pane) { item in
                    Label(item.rawValue, systemImage: item.symbol).tag(item).padding(.vertical, 4)
                }.listStyle(.sidebar)
                    .overlay { if matches.isEmpty { Text("No settings found").foregroundStyle(.secondary) } }
            }.frame(width: 205)
            Divider()
            content(pane).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TransferLauncher: View {
    let pane: PreferencePane
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: pane.rawValue, subtitle: "Active profile")
            Form {
                Text(pane == .integrations
                     ? "Review platform transactions and match payments before importing. Choose a provider or statement in the workspace."
                     : "Review storage usage, import statements, export a private backup or recover a separate copy.")
                Button("Open Import & Backup…") { dismiss(); open() }.buttonStyle(.studioPrimary)
            }.studioForm()
        }
    }
}
