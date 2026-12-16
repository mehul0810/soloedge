import Foundation
import LedgerCore
import Testing

private func withProfiles(_ body: (LocalProfiles, LedgerLaunchLocation) throws -> Void) throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: parent) }
    let location = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { parent })
    try body(LocalProfiles(location: location), location)
}

@Test func profilesPersistWithoutMovingOrMixingRecords() throws {
    try withProfiles { library, original in
        #expect(try library.profiles().isEmpty)
        var legacy = try InvoiceWorkspace(store: LedgerFileStore(fileURL: original.fileURL))
        _ = try legacy.addCompany(name: "Previous")
        let bytes = try Data(contentsOf: original.fileURL)
        for name in ["Studio", "Personal"] {
            let profile = try library.create("  " + name + "  ")
            let location = try library.location(for: profile)
            var workspace = try InvoiceWorkspace(store: LedgerFileStore(fileURL: location.fileURL))
            #expect(workspace.canRestoreBackup)
            _ = try workspace.addCompany(name: name)
            #expect(try RecoveryLibrary(location: location).copies().isEmpty)
            if name == "Studio" {
                let copy = try RecoveryLibrary(location: location).recover(LedgerFileStore.previewBackup(bytes))
                #expect(copy.deletingLastPathComponent().path == location.fileURL.deletingLastPathComponent().path)
            }
        }
        let reopened = LocalProfiles(location: original)
        #expect(try reopened.profiles() == [.original, .named("Personal"), .named("Studio")])
        for profile in try reopened.profiles() {
            let url = try reopened.location(for: profile).fileURL
            let saved = try LedgerFileStore(fileURL: url).load()
            #expect(saved.companies.map(\.name) == [profile == .original ? "Previous" : profile.title])
        }
        #expect(try Data(contentsOf: original.fileURL) == bytes)
    }
}

@Test func profileNamesCannotEscapeOrReplaceAProfile() throws {
    try withProfiles { library, original in
        for name in ["", "   ", ".", "..", "../legacy", "a/b", "a:b", "a\nb", ".hidden", "Existing ledger", String(repeating: "a", count: 51)] {
            #expect(throws: LocalProfileError.invalidName) { try library.create(name) }
            #expect(throws: LocalProfileError.invalidName) { try library.location(for: .named(name)) }
        }
        _ = try library.create("Café")
        #expect(throws: LocalProfileError.duplicateName) { try library.create(" CAFE\u{301} ") }
        #expect(!FileManager.default.fileExists(atPath: original.fileURL.path))
        #expect(throws: LocalProfileError.unavailable) { try library.location(for: .original) }
    }
}

@Test func linkedProfilesAndLedgersAreRejected() throws {
    try withProfiles { library, original in
        let files = FileManager.default
        let profile = try library.create("Profile A")
        let file = try library.location(for: profile).fileURL
        let folder = file.deletingLastPathComponent().deletingLastPathComponent()
        try files.createSymbolicLink(at: folder.appendingPathComponent("Alias"), withDestinationURL: file.deletingLastPathComponent())
        #expect(throws: LocalProfileError.unavailable) { try library.location(for: .named("Alias")) }
        #expect(try library.profiles() == [profile])
        try LedgerFileStore(fileURL: original.fileURL).save(LedgerSnapshot())
        try files.createSymbolicLink(at: file, withDestinationURL: original.fileURL)
        #expect(throws: LocalProfileError.unavailable) { try library.location(for: profile) }
        let second = try library.create("Profile B")
        try files.linkItem(at: original.fileURL, to: library.location(for: second).fileURL)
        #expect(throws: LocalProfileError.unavailable) { try library.location(for: second) }
    }
}

@Test func recoveredCopiesRemainAccessibleEvenIfOriginalWasNeverSaved() throws {
    try withProfiles { library, original in
        let source = try library.location(for: library.create("Studio"))
        var model = try InvoiceWorkspace(store: LedgerFileStore(fileURL: source.fileURL))
        _ = try model.addCompany(name: "Recovered example")
        let backup = try BackupCandidate.preview(source.fileURL)
        let copy = try RecoveryLibrary(location: original).recover(backup)
        #expect(try library.profiles() == [.original, .named("Studio")])
        let reopened = try RecoveryLibrary(location: library.location(for: .original)).open(copy)
        #expect(reopened.snapshot.companies.first?.name == "Recovered example")
        #expect(!FileManager.default.fileExists(atPath: original.fileURL.path))
    }
}
