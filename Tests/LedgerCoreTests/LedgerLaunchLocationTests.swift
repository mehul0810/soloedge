import Foundation
import LedgerCore
import Testing

@Test func demoPathIsOptInAndNeverTouchesNormalApplicationSupport() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false,
                              attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: root) }

    let support = root.appendingPathComponent("Synthetic Application Support")
    let normal = try LedgerLaunchLocation.prepare(arguments: [], applicationSupport: { support },
                                                  temporaryDirectory: root)
    #expect(!normal.isDemo)
    #expect(normal.fileURL.path == support.appendingPathComponent("SoloEdge/ledger.soloedge.json").path)
    let actualMode = try files.attributesOfItem(atPath: normal.fileURL.deletingLastPathComponent().path)
    #expect((actualMode[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    let actual = try LedgerFileStore(fileURL: normal.fileURL)
    try actual.save(LedgerSnapshot())
    let before = try Data(contentsOf: normal.fileURL)

    let demo = root.appendingPathComponent("soloedge-demo-test")
    try files.createDirectory(at: demo, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let marker = demo.appendingPathComponent(".soloedge-disposable-demo")
    #expect(files.createFile(atPath: marker.path, contents: Data(), attributes: [.posixPermissions: 0o600]))

    var defaultCalled = false
    func forbiddenFallback() -> URL {
        defaultCalled = true
        return support
    }
    let separate = try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", demo.path],
                                                    applicationSupport: forbiddenFallback, temporaryDirectory: root)
    #expect(separate.isDemo && separate.fileURL != normal.fileURL)
    #expect(!files.fileExists(atPath: separate.fileURL.path))
    try LedgerFileStore(fileURL: separate.fileURL).save(LedgerSnapshot())
    #expect(try Data(contentsOf: normal.fileURL) == before)
    #expect(throws: LedgerLaunchError.invalidArguments) {
        try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir"], applicationSupport: forbiddenFallback,
                                         temporaryDirectory: root)
    }
    #expect(throws: LedgerLaunchError.unsafeDemoDirectory) {
        try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", support.path],
                                         applicationSupport: forbiddenFallback, temporaryDirectory: root)
    }

    try files.removeItem(at: separate.fileURL) // This test's generated ledger only.
    try files.createSymbolicLink(at: separate.fileURL, withDestinationURL: normal.fileURL)
    #expect(throws: LedgerLaunchError.unsafeDemoDirectory) {
        try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", demo.path],
                                         applicationSupport: forbiddenFallback, temporaryDirectory: root)
    }
    try files.removeItem(at: separate.fileURL) // This test's generated link only.
    try files.linkItem(at: normal.fileURL, to: separate.fileURL)
    #expect(throws: LedgerLaunchError.unsafeDemoDirectory) {
        try LedgerLaunchLocation.prepare(arguments: ["--demo-ledger-dir", demo.path],
                                         applicationSupport: forbiddenFallback, temporaryDirectory: root)
    }
    #expect(!defaultCalled)
    #expect(try Data(contentsOf: normal.fileURL) == before)
}
