import LedgerCore
import SwiftUI

struct InvoiceProjectPicker: View {
    let projects: [ClientProject]
    let names: [UUID: String]
    let selection: UUID
    let choose: (UUID) -> Void
    @State private var showing = false
    @State private var query = ""
    @FocusState private var searching: Bool

    private func title(_ project: ClientProject) -> String {
        let name = (names[project.companyID] ?? "Client") + " · " + project.name
        guard let reference = project.details?.reference, !reference.isEmpty else { return name }
        return name + " · " + reference
    }

    private func select(_ project: ClientProject) {
        showing = false
        if selection != project.id { choose(project.id) }
    }

    var body: some View {
        let current = projects.first { $0.id == selection }.map(title) ?? "Choose client and project"
        Button {
            query = ""
            showing = true
        } label: {
            HStack {
                Text(current).lineLimit(2).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
            }.padding(.vertical, 6)
        }
        .buttonStyle(.studioRow).help(current)
        .accessibilityLabel("Client and project, " + current)
        .popover(isPresented: $showing) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = projects.filter { term.isEmpty || title($0).localizedCaseInsensitiveContains(term) }
            VStack(spacing: 8) {
                TextField("Find a client or project", text: $query)
                    .controlSize(.large).focused($searching)
                    .onSubmit { if let first = matches.first { select(first) } }
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(matches) { project in
                            Button { select(project) } label: {
                                HStack {
                                    Text(title(project)).multilineTextAlignment(.leading)
                                    Spacer()
                                    if project.id == selection { Image(systemName: "checkmark") }
                                }.padding(7)
                            }.buttonStyle(.studioRow)
                        }
                        if matches.isEmpty {
                            Text("No matching clients or projects").foregroundStyle(.secondary).padding(8)
                        }
                    }
                }
            }.frame(width: 365, height: 260).padding(14)
                .onAppear { searching = true }
        }
    }
}
