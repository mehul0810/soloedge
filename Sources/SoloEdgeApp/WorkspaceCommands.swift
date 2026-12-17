import SwiftUI

struct WorkspaceActions {
    let newInvoice: () -> Void
    let newExpense: () -> Void
    let search: () -> Void
    let palette: () -> Void
    let recurring: () -> Void
    let followUps: () -> Void
    let navigate: (WorkspacePage) -> Void
}

extension FocusedValues {
    @Entry var workspaceActions: WorkspaceActions?
}

struct WorkspaceCommands: Commands {
    @FocusedValue(\.workspaceActions) private var actions

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Invoice…") { actions?.newInvoice() }.keyboardShortcut("n").disabled(actions == nil)
            Button("New Expense…") { actions?.newExpense() }
                .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(actions == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Search All Records…") { actions?.search() }.keyboardShortcut("f").disabled(actions == nil)
        }
        CommandMenu("Go") {
            Button("Find Command…") { actions?.palette() }.keyboardShortcut("k").disabled(actions == nil)
            Divider()
            ForEach(Array(WorkspacePage.allCases.enumerated()), id: \.element) { index, page in
                Button(page.rawValue) { actions?.navigate(page) }
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1)))) : nil)
                    .disabled(actions == nil)
            }
        }
        SidebarCommands()
        ToolbarCommands()
    }
}

struct WorkspaceToolbar: CustomizableToolbarContent {
    let actions: WorkspaceActions
    let page: WorkspacePage
    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "find", placement: .automatic) {
            Button("Search", systemImage: "magnifyingglass", action: actions.search)
                .labelStyle(.iconOnly).help("Search all records (⌘F)")
        }
        ToolbarItem(id: "expense", placement: .automatic) {
            if page != .expenses {
                Button("New Expense", systemImage: "creditcard", action: actions.newExpense)
                    .labelStyle(.iconOnly).help("Record an expense (⇧⌘E)")
            }
        }
        ToolbarItem(id: "invoice", placement: .primaryAction) {
            if page != .invoices && page != .overview {
                Button("New Invoice", systemImage: "doc.badge.plus", action: actions.newInvoice)
                    .labelStyle(.iconOnly).help("Create a draft (⌘N)")
            }
        }
    }
}

struct CommandPalette: View {
    let actions: WorkspaceActions
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var typing: Bool

    private struct Command: Identifiable {
        let id: String
        let symbol: String
        let perform: () -> Void
    }

    private var matches: [Command] {
        let commands = [
            Command(id: "New invoice", symbol: "doc.badge.plus", perform: actions.newInvoice),
            Command(id: "New expense", symbol: "creditcard", perform: actions.newExpense),
            Command(id: "Search all records", symbol: "magnifyingglass", perform: actions.search),
            Command(id: "Recurring invoices", symbol: "repeat", perform: actions.recurring),
            Command(id: "Payment follow-ups", symbol: "calendar", perform: actions.followUps)
        ] + WorkspacePage.allCases.map { page in
            Command(id: "Go to " + page.rawValue, symbol: page.symbol) { actions.navigate(page) }
        }
        return commands.filter { query.isEmpty || $0.id.localizedCaseInsensitiveContains(query) }
    }

    private func choose(_ command: Command) {
        dismiss()
        Task { @MainActor in command.perform() }
    }

    var body: some View {
        let choices = matches
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a command or screen", text: $query).textFieldStyle(.plain)
                    .font(.title3).focused($typing)
                    .onChange(of: query) { selected = 0 }
                    .onSubmit { if choices.indices.contains(selected) { choose(choices[selected]) } }
                    .onKeyPress(.downArrow) { selected = min(max(0, choices.count - 1), selected + 1); return .handled }
                    .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
                Button("Close") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if choices.isEmpty {
                ContentUnavailableView("No matching commands", systemImage: "magnifyingglass")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(Array(choices.enumerated()), id: \.element.id) { index, command in
                                Button { choose(command) } label: {
                                    Label(command.id, systemImage: command.symbol)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10).contentShape(Rectangle())
                                }.buttonStyle(.studioRow).id(index)
                                    .background(Color.accentColor.opacity(index == selected ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
                                    .accessibilityAddTraits(index == selected ? .isSelected : [])
                            }
                        }.padding(8)
                    }.onChange(of: selected) { proxy.scrollTo(selected) }
                }
            }
        }.frame(width: 480, height: 395).studioSurface().onAppear { typing = true }
    }
}
