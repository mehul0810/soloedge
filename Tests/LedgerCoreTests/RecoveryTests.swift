import Foundation
import LedgerCore
import Testing

@Test func recoveryReopensPrivateCopiesBesideAnUnreadableLedger() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: base) }
    let location = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { base })
    let library = RecoveryLibrary(location: location)
    let original = Data("invalid".utf8)
    try original.write(to: location.fileURL)
    #expect(throws: (any Error).self) { try BackupCandidate.preview(location.fileURL) }

    let file = base.appendingPathComponent("archive.soloedge.json")
    var seed = try InvoiceWorkspace(store: LedgerFileStore(fileURL: file))
    try seed.recordExpense(amount: "12", currency: "USD", date: .now)
    let before = try Data(contentsOf: file)
    let link = base.appendingPathComponent("link.soloedge.json")
    try manager.createSymbolicLink(at: link, withDestinationURL: file)
    try original.write(to: base.appendingPathComponent("other.json"))
    let paths = try BackupCandidate.list(in: base).map(\.url.path)
    #expect(paths == [file.path])
    #expect(throws: LedgerStorageError.invalidFileURL) { try BackupCandidate.preview(link) }

    let preview = try BackupCandidate.preview(file)
    let first = try library.recover(preview)
    let second = try library.recover(preview)
    #expect(first != second)
    #expect(try Set(library.copies().map(\.url.path)) == [first.path, second.path])
    let selected = try #require(library.copies().first { $0.url.path == first.path })
    var session = try library.open(selected.url)
    try session.recordExpense(amount: "20", currency: "INR", date: .now)
    #expect(try library.open(first).snapshot.expenses.count == 2)
    #expect(try library.open(second).snapshot.expenses.count == 1)
    #expect(try Data(contentsOf: location.fileURL) == original)
    #expect(try Data(contentsOf: file) == before)
    #expect(throws: LedgerStorageError.invalidFileURL) { try library.open(file) }
    try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: second.path)
    #expect(throws: LedgerStorageError.invalidFileURL) { try library.open(second) }
}
