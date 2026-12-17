import AppKit
import LedgerCore
import SwiftUI

struct VaultRestore: View {
    let root: URL
    let temporary: Bool
    let finished: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var file: URL?
    @State private var key = ""
    @State private var preview: VaultSnapshot?
    @State private var preferences: PortableSettings?
    @State private var selected = Set<String>()
    @State private var settings = false
    @State private var busy = false
    @State private var message: String?
    @State private var completed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioSheetHeader(title: completed ? "Profiles restored" : "Restore encrypted backup", subtitle: subtitle)
            VStack(alignment: .leading, spacing: 14) {
                if !completed {
                    if let preview {
                        Text("Choose profiles to restore as new copies").font(.headline)
                        List(preview.profiles, id: \.self) { name in
                            Toggle(name, isOn: Binding(get: { selected.contains(name) }, set: { on in
                                if on { selected.insert(name) } else { selected.remove(name) }
                            }))
                        }
                        .listStyle(.plain).frame(height: 154)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
                        if let preferences {
                            Text("Accounting time zone · " + preferences.zone +
                                 (preferences.fiscalMonth == 4 ? "   April–March" : "   January–December"))
                            if !temporary {
                                Toggle("Replace shared calendar and invoice view preferences on this Mac", isOn: $settings)
                                if settings {
                                    Text("All profiles will use the restored calendar. Report dates can shift.")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Text("Business settings follow each profile. Reconnect payment platforms separately. Any automatic backup plan on this Mac will include the new profiles.")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Button("Choose File…") {
                                let panel = NSOpenPanel()
                                panel.allowsMultipleSelection = false
                                if panel.runModal() == .OK { file = panel.url; message = nil }
                            }.buttonStyle(.studioSecondary)
                            Text(file?.lastPathComponent ?? "No file chosen").lineLimit(1).truncationMode(.middle)
                        }
                        Text("Recovery key").font(.headline)
                        SecureField("Recovery key", text: $key).controlSize(.large)
                    }
                }
                if let message {
                    Text(message).textSelection(.enabled)
                        .foregroundStyle(completed ? Color.primary : Color.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if completed {
                    Button("Done") { dismiss() }.buttonStyle(.studioPrimary).keyboardShortcut(.cancelAction)
                } else {
                    Button("Cancel") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                    if preview == nil {
                        Button("Verify Backup") { verify() }
                            .buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction).disabled(file == nil || key.isEmpty)
                    } else {
                        Button("Restore as New Profiles") { restore() }
                            .buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
                    }
                }
            }
            .studioFooter()
        }
        .disabled(busy).frame(width: 560).studioSurface().interactiveDismissDisabled(busy)
    }

    private var subtitle: String {
        if completed { return "Your original profiles are unchanged." }
        if let preview { return "Backup from " + preview.created.formatted(date: .long, time: .shortened) }
        return "Select a downloaded .soloedgevault file from Finder. Your current profiles will stay intact."
    }

    private func verify() {
        guard let file else { return }
        busy = true
        message = nil
        let secret = key
        Task {
            defer { busy = false }
            do {
                let snapshot = try await Task.detached(priority: .utility) {
                    try Vault.open(file, key: secret)
                }.value
                preferences = try PortableSettings.decode(snapshot.settings)
                preview = snapshot
                selected = Set(snapshot.profiles)
                key = ""
            } catch {
                message = (error as? VaultError)?.localizedDescription ??
                    "Couldn’t validate this backup. Check the file, download status and recovery key."
            }
        }
    }

    private func restore() {
        guard let preview else { return }
        let names = selected
        let destination = root
        busy = true
        Task {
            defer { busy = false }
            do {
                let added = try await Task.detached(priority: .utility) {
                    try preview.restore(to: destination, selecting: names)
                }.value
                if settings && !temporary { preferences?.apply() }
                completed = true
                message = "Restored " + added.joined(separator: ", ") + ". Choose a profile to review its records."
            } catch {
                message = "Restoration stopped. Check the profile list for any completed copies and available storage before retrying."
            }
            finished()
        }
    }
}
