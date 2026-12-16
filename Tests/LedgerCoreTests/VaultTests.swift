import Foundation
import LedgerCore
import Testing

struct VaultTests {
    private func fixture(_ body: (URL, URL, LocalProfiles) throws -> Void) throws {
        let files = FileManager.default
        let parent = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: parent) }
        let folder = parent.appendingPathComponent("Backups")
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        let location = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { parent })
        try body(location.fileURL.deletingLastPathComponent(), folder, LocalProfiles(location: location))
    }

    @Test func encryptedBackupRestoresNewProfilesSettingsAndRecoveredFiles() throws {
        try fixture { root, output, profiles in
            let key = Vault.generateKey()
            let settings = try PortableSettings(zone: "Asia/Kolkata", fiscalMonth: 4).encoded()
            _ = try profiles.create("Empty")
            let name = "Sample Studio"
            let main = try profiles.location(for: profiles.create(name))
            let source = main.fileURL.deletingLastPathComponent()
            var model = try InvoiceWorkspace(store: LedgerFileStore(fileURL: main.fileURL))
            _ = try model.addCompany(name: "Fictional Client")
            let original = try Data(contentsOf: main.fileURL)
            let recovered = try RecoveryLibrary(location: main).recover(LedgerFileStore.previewBackup(original))
            let legacy = root.appendingPathComponent("ledger.soloedge.json")
            try LedgerFileStore(fileURL: legacy).save(LedgerSnapshot())
            let token = try Vault.changeToken(root: root, settings: settings)
            var business = BusinessProfile()
            business.name = "Mock Consultancy"
            try business.save(in: source, replacing: BusinessProfile())
            #expect(try Vault.changeToken(root: root, settings: settings) != token)
            let labels = try JSONEncoder().encode(["PayPal": "Example account"])
            #expect(FileManager.default.createFile(atPath: source.appendingPathComponent("providers.json").path,
                                                   contents: labels, attributes: [.posixPermissions: 0o600]))
            try Data("Excluded".utf8).write(to: source.appendingPathComponent("secret.txt"))
            let file = try Vault.backup(root: root, settings: settings, to: output, key: key)
            let bytes = try Data(contentsOf: file)
            for secret in [name, "Mock Consultancy", "Example account", "Fictional Client", "Asia/Kolkata", key] {
                #expect(bytes.range(of: Data(secret.utf8)) == nil)
            }
            let snapshot = try Vault.open(file, key: key)
            #expect(snapshot.settings == settings)
            #expect(snapshot.profiles == ["Empty", "Existing ledger", name])
            #expect(throws: VaultError.selection) { try snapshot.restore(to: root, selecting: ["Unknown"]) }
            let restored = try snapshot.restore(to: root, selecting: [name])
            #expect(restored.count == 1)
            let copy = try profiles.location(for: .named(#require(restored.first)))
            #expect(copy.fileURL != main.fileURL)
            #expect(try Data(contentsOf: copy.fileURL) == original)
            #expect(try Data(contentsOf: main.fileURL) == original)
            #expect(try RecoveryLibrary(location: copy).copies().map { $0.url.lastPathComponent } == [recovered.lastPathComponent])
            let folder = copy.fileURL.deletingLastPathComponent()
            #expect(try BusinessProfile.load(in: folder) == business)
            #expect(try Data(contentsOf: folder.appendingPathComponent("providers.json")) == labels)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("secret.txt").path))
            let fresh = output.deletingLastPathComponent().appendingPathComponent("Fresh")
            try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            #expect(try snapshot.restore(to: fresh) == ["Empty", "Restored ledger", name])
            #expect(try Data(contentsOf: fresh.appendingPathComponent("Profiles/Restored ledger/ledger.soloedge.json")) == Data(contentsOf: legacy))
        }
    }

    @Test func damagedOrUnauthenticatedSnapshotsNeverRestore() throws {
        try fixture { root, output, profiles in
            let key = Vault.generateKey()
            let settings = try PortableSettings(zone: "UTC", fiscalMonth: 1).encoded()
            #expect(throws: VaultError.empty) { try Vault.backup(root: root, settings: settings, to: output, key: key) }
            _ = try profiles.create("Blank")
            let file = try Vault.backup(root: root, settings: settings, to: output, key: key)
            #expect(throws: VaultError.invalidKey) { try Vault.open(file, key: "guess") }
            #expect(throws: VaultError.authentication) { try Vault.open(file, key: Vault.generateKey()) }
            var bytes = try Data(contentsOf: file)
            bytes[bytes.count - 2] ^= 1
            try bytes.write(to: file)
            #expect(throws: VaultError.authentication) { try Vault.open(file, key: key) }
            #expect(try profiles.profiles() == [.named("Blank")])
        }
    }

    @Test func rejectsLinksAndUnsafeDestinations() throws {
        try fixture { root, output, profiles in
            let files = FileManager.default
            let key = Vault.generateKey()
            let source = try profiles.location(for: profiles.create("Test"))
            let settings = try PortableSettings(zone: "UTC", fiscalMonth: 1).encoded()
            #expect(throws: VaultError.unsafeLocation) {
                try Vault.backup(root: root, settings: settings, to: source.fileURL.deletingLastPathComponent(), key: key)
            }
            let master = output.appendingPathComponent("unrelated")
            try LedgerFileStore(fileURL: master).save(LedgerSnapshot())
            try files.createSymbolicLink(at: source.fileURL, withDestinationURL: master)
            #expect(throws: VaultError.unsafeLocation) { try Vault.backup(root: root, settings: settings, to: output, key: key) }
            try files.removeItem(at: source.fileURL)
            try files.linkItem(at: master, to: source.fileURL)
            #expect(throws: VaultError.unsafeLocation) { try Vault.backup(root: root, settings: settings, to: output, key: key) }
            try files.removeItem(at: source.fileURL)
            let alias = root.appendingPathComponent("Profiles/Alias")
            try files.createSymbolicLink(at: alias, withDestinationURL: output)
            #expect(throws: VaultError.unsafeLocation) { try Vault.backup(root: root, settings: settings, to: output, key: key) }
            #expect(try Vault.snapshots(in: output).isEmpty)
        }
    }

    @Test func refusesInvalidSettingsOversizeInputAndLinkedRestoreRoot() throws {
        try fixture { root, output, profiles in
            let key = Vault.generateKey()
            let source = try profiles.location(for: profiles.create("Test"))
            let settings = try PortableSettings(zone: "UTC", fiscalMonth: 1).encoded()
            #expect(throws: (any Error).self) {
                try Vault.backup(root: root, settings: Data(), to: output, key: key)
            }
            let file = try Vault.backup(root: root, settings: settings, to: output, key: key)
            let snapshot = try Vault.open(file, key: key)
            let alias = output.appendingPathComponent("Alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
            #expect(throws: VaultError.unsafeLocation) { try snapshot.restore(to: alias) }
            #expect(try profiles.profiles() == [.named("Test")])
            #expect(FileManager.default.createFile(atPath: source.fileURL.path,
                                                   contents: Data(), attributes: [.posixPermissions: 0o600]))
            let ledger = try FileHandle(forWritingTo: source.fileURL)
            try ledger.truncate(atOffset: UInt64(LedgerFileStore.backupLimitBytes + 1))
            try ledger.close()
            #expect(throws: VaultError.tooLarge) {
                try Vault.backup(root: root, settings: settings, to: output, key: key)
            }
            #expect(try Vault.snapshots(in: output) == [file])
        }
    }

    @Test func retentionIsAdvisoryAndCalendarBased() throws {
        try fixture { root, output, profiles in
            _ = try profiles.create("Empty")
            let settings = try PortableSettings(zone: "UTC", fiscalMonth: 1).encoded()
            let file = try Vault.backup(root: root, settings: settings, to: output, key: Vault.generateKey())
            #expect(try Vault.snapshots(in: output) == [file])
            let urls = (0..<410).map { day in
                output.appendingPathComponent("SoloEdge-\(1750000000000 - day * 86400000)-\(UUID().uuidString).soloedgevault")
            }
            let keep = Vault.retained(urls.reversed())
            #expect(Set(urls.prefix(30)).isSubset(of: keep))
            #expect(keep.count > 40 && keep.count <= 54)
            #expect(!keep.contains(urls[409]))
            #expect(try Vault.snapshots(in: output) == [file])
        }
    }
}
