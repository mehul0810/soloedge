import Foundation
import LedgerCore

/// Run with BackupController.swift and LedgerCore. Temporary mode never uses a real
/// Keychain item, real preferences, cloud folder or Application Support directory.
@main struct BackupControllerSmoke {
    @MainActor static func main() async throws {
        let files = FileManager.default
        let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: parent) }
        let a = parent.appendingPathComponent("First"), b = parent.appendingPathComponent("Second")
        for folder in [a, b] { try files.createDirectory(at: folder, withIntermediateDirectories: false) }
        let launch = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { parent })
        let profiles = LocalProfiles(location: launch)
        let name = try profiles.create("Test")
        let root = name.root(for: try profiles.location(for: name))
        let key = Vault.generateKey()
        let controller = BackupController(temporary: true)
        let prefs = PortableSettings(zone: "Asia/Kolkata", fiscalMonth: 4)
        do {
            try controller.configure(folders: [a, a], root: root, newKey: key, automatic: false)
            preconditionFailure("Duplicate destinations accepted")
        } catch BackupFailure.destination {}
        try controller.configure(folders: [a, b], root: root, newKey: key, automatic: false)
        await controller.run(root: root, settings: prefs, manual: false)
        let initial = try Vault.snapshots(in: a)
        precondition(initial.isEmpty)
        await controller.run(root: root, settings: prefs, manual: true)
        precondition(!controller.failed, controller.status)
        for folder in [a, b] {
            let files = try Vault.snapshots(in: folder)
            precondition(files.count == 1)
            let restored = try Vault.open(files[0], key: key)
            let settings = try PortableSettings.decode(restored.settings)
            precondition(settings == prefs && restored.profiles == ["Test"])
        }
        await controller.inspect(b)
        await controller.run(root: root, settings: prefs, manual: true)
        let second = try Vault.snapshots(in: b)
        precondition(second.map(\.lastPathComponent) == controller.history.map(\.lastPathComponent))
        try files.removeItem(at: b)
        await controller.run(root: root, settings: prefs, manual: true)
        let first = try Vault.snapshots(in: a)
        precondition(controller.failed && first.count == 3)
        let changed = Vault.generateKey()
        try controller.configure(folders: [a], root: root, newKey: changed, automatic: false)
        await controller.run(root: root, settings: prefs, manual: true)
        precondition(!controller.failed, controller.status)
        let rotated = try Vault.snapshots(in: a)
        let latest = try Vault.open(rotated[0], key: changed)
        precondition(latest.profiles == ["Test"])
        _ = try Vault.open(first[0], key: key)
        print("Verified two local destinations, selected history, missing secondary, manual-only mode and recovery key changes.")
    }
}
