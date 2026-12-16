import SwiftUI

struct WorkspaceActions {
    let newInvoice: () -> Void
    let newExpense: () -> Void
    let search: () -> Void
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
