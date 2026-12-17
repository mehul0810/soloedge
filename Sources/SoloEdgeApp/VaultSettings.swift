import AppKit
import LedgerCore
import SwiftUI

struct VaultSettings: View {
    let controller: BackupController
    let root: URL
    let temporary: Bool
    let settings: PortableSettings
    @State private var configuring = false
    @State private var history = false

    var body: some View {
        VStack(spacing: 0) {
            StudioSheetHeader(title: "Backup & Sync", subtitle: "Encrypted backups for all profiles on this Mac")
            Form {
                Section("Encrypted workspace backup") {
                    Text("Back up all current and future profiles, invoices, embedded receipts, recovered copies and portable settings. API secrets and external exports stay out of the backup.")
                        .fixedSize(horizontal: false, vertical: true)
                    if temporary {
                        Text("Temporary test folder. Automatic backups and Keychain storage are off.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(controller.destinations, id: \.self) { url in
                        LabeledContent("Folder", value: url.path).lineLimit(2).truncationMode(.middle)
                    }
                    if !controller.status.isEmpty {
                        Text(controller.status).foregroundStyle(controller.failed ? Color.red : Color.secondary)
                            .textSelection(.enabled)
                    }
                    if controller.busy { ProgressView("Checking backups…") }
                    HStack {
                        Button(controller.hasKey ? "Change Folders…" : "Set Up Backup…") { configuring = true }
                            .buttonStyle(.studioPrimary)
                        if controller.hasKey {
                            Button("Back Up Now") {
                                Task { await controller.run(root: root, settings: settings, manual: true) }
                            }.buttonStyle(.studioSecondary)
                            Button("History…") { history = true }.buttonStyle(.studioSecondary).disabled(controller.destinations.isEmpty)
                        }
                    }.disabled(controller.busy)
                }
                Section("Backup schedule") {
                    LabeledContent("Automatic backup", value: controller.automatic ? "On" : "Off")
                    if controller.automatic {
                        Button("Pause Automatic Backups") { controller.pause() }.buttonStyle(.studioSecondary).disabled(controller.busy)
                    }
                    Text("While a profile is open, SoloEdge checks for changes every minute. Check Finder for iCloud Drive or Google Drive upload status. Local verification cannot confirm a cloud upload.")
                        .foregroundStyle(.secondary)
                }
                Section("Recovery") {
                    Text("Keep the recovery key separate from your Mac and your backup folders. To recover, switch profiles and choose Restore Encrypted Backup. Choose new destination folders after moving Macs.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .studioForm()
        }
        .studioSurface()
        .sheet(isPresented: $configuring) {
            VaultSetup(controller: controller, root: root, temporary: temporary, settings: settings)
        }
        .sheet(isPresented: $history) { VaultHistory(controller: controller) }
    }
}

private struct VaultSetup: View {
    @Environment(\.dismiss) private var dismiss
    let controller: BackupController
    let root: URL
    let temporary: Bool
    let settings: PortableSettings
    @State private var folders: [URL] = []
    @State private var automatic = false
    @State private var acknowledged = false
    @State private var recoveryKey = Vault.generateKey()
    @State private var replaceKey = false
    @State private var confirmMissing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioSheetHeader(title: "Back up all profiles", subtitle: "Choose up to two private folders for encrypted copies.")
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Backup folders").font(.headline)
                    Text("Choose a folder in iCloud Drive, Google Drive for desktop or on a local drive. A second folder receives an independent encrypted copy.")
                        .foregroundStyle(.secondary)
                    ForEach(folders, id: \.self) { url in
                        HStack {
                            Text(url.path).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { folders.removeAll { $0 == url } }.buttonStyle(.studioDestructive)
                        }
                    }
                    if folders.count < 2 {
                        Button(folders.isEmpty ? "Choose Folder…" : "Add Second Folder…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            panel.canChooseFiles = false
                            panel.prompt = "Choose Backup Folder"
                            if panel.runModal() == .OK, let url = panel.url, !folders.contains(url) { folders.append(url) }
                        }.buttonStyle(.studioSecondary)
                    }
                    if controller.missingCount > 0 {
                        Toggle("Remove unavailable folders from the schedule when saving", isOn: $confirmMissing)
                    }
                    Divider()
                    Text("Recovery key").font(.headline)
                    if controller.hasKey && !temporary {
                        Toggle("Create a new key for future backups", isOn: $replaceKey)
                        if replaceKey { Text("Older backups still need their original recovery key.") }
                    }
                    if !controller.hasKey || replaceKey {
                        Text(recoveryKey).font(.body.monospaced()).textSelection(.enabled)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(InvoiceStudio.cobalt.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        Text(temporary ? "This test key will be lost on quit. Save it separately to test recovery." :
                             "Save this key in a password manager. SoloEdge keeps a local copy in Keychain. Losing both copies makes recovery impossible.")
                        Toggle("I saved the recovery key separately", isOn: $acknowledged)
                    } else {
                        Text("New backups will use your existing key. Removing a folder leaves its files intact.")
                    }
                    if !temporary {
                        Divider()
                        Toggle("Automatically back up changes to all profiles, including future and restored profiles", isOn: $automatic)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 12)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.studioSecondary).keyboardShortcut(.cancelAction)
                Button("Save and Back Up") {
                    do {
                        try controller.configure(folders: folders, root: root,
                                                 newKey: controller.hasKey && !replaceKey ? nil : recoveryKey, automatic: automatic)
                        dismiss()
                        Task { await controller.run(root: root, settings: settings, manual: true) }
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction)
                    .disabled(folders.isEmpty || ((!controller.hasKey || replaceKey) && !acknowledged) ||
                              (controller.missingCount > 0 && !confirmMissing))
            }
            .studioFooter()
        }
        .frame(width: 570, height: 560)
        .studioSurface()
        .onAppear { folders = controller.destinations; automatic = controller.automatic }
    }
}

private struct VaultHistory: View {
    @Environment(\.dismiss) private var dismiss
    let controller: BackupController
    @State private var index = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioSheetHeader(title: "Backup history", subtitle: "Snapshots in the selected folder")
            VStack(alignment: .leading, spacing: 14) {
                Picker("Folder", selection: $index) {
                    ForEach(controller.destinations.indices, id: \.self) { i in
                        Text(controller.destinations[i].path).tag(i)
                    }
                }.lineLimit(1).truncationMode(.middle).disabled(controller.busy)
                Text("Recommended points cover the latest 30 days, 12 weeks and 12 months with snapshots. Older files remain until you remove them in Finder.")
                    .foregroundStyle(.secondary)
                if controller.busy { ProgressView() }
                if controller.failed { Text(controller.status).foregroundStyle(.red) }
                List(controller.history, id: \.self) { url in
                    HStack {
                        let timestamp = Double(url.lastPathComponent.split(separator: "-")[1]) ?? 0
                        Text(Date(timeIntervalSince1970: timestamp / 1000).formatted(date: .abbreviated, time: .standard))
                        Spacer()
                        Text(controller.recommended.contains(url) ? "Recommended" : "Additional")
                            .foregroundStyle(controller.recommended.contains(url) ? InvoiceStudio.cobalt : Color.secondary)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.studioSecondary)
                    }
                }.listStyle(.plain).overlay {
                    if controller.history.isEmpty && !controller.busy {
                        Text("No local snapshots found.").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 24).padding(.top, 16)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.studioPrimary).keyboardShortcut(.defaultAction)
            }
            .studioFooter()
        }
        .frame(width: 600, height: 470)
        .studioSurface()
        .task(id: index) {
            if controller.destinations.indices.contains(index) { await controller.inspect(controller.destinations[index]) }
        }
    }
}
