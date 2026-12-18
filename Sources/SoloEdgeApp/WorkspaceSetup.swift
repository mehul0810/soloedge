import SwiftUI
import LedgerCore

extension EnvironmentValues {
    @Entry var importRequest = 0
}

enum SetupGoal: Hashable { case client, project, invoice }
enum SetupRoute: Hashable, Identifiable {
    case client(SetupGoal), choose(SetupGoal), project(UUID, SetupGoal)
    var id: Self { self }
}

struct ClientChooser: View {
    let snapshot: LedgerSnapshot
    @State var selected: UUID?
    let choose: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let clients = snapshot.companies.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 0) {
            StudioSheetHeader(title: "New project", subtitle: "Choose the client for this project")
            TextField("Find a client", text: $query).textFieldStyle(.roundedBorder).padding()
            List(clients, selection: $selected) { client in Text(client.name).tag(client.id) }
                .overlay { if clients.isEmpty { Text("No matching clients").foregroundStyle(.secondary) } }
            HStack {
                Button("New client…") { choose(nil) }.buttonStyle(.studioLink)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.studioSecondary)
                Button("Continue") { choose(selected) }.buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction)
                    .disabled(!clients.contains { $0.id == selected })
            }.studioFooter()
        }.frame(width: 460, height: 410)
    }
}
