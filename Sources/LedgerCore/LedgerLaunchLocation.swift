import Darwin
import Foundation

public enum LedgerLaunchError: Error, Equatable {
    case invalidArguments
    case unsafeDemoDirectory
}

/// No arguments retain the normal Application Support location. Demo mode
/// accepts only a private, owned, immediately nested temporary workspace.
public struct LedgerLaunchLocation {
    public let fileURL: URL
    public let isDemo: Bool

    public static func prepare(arguments: [String], applicationSupport: () throws -> URL,
                               temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> Self {
        let manager = FileManager.default
        if arguments.isEmpty {
            let directory = try applicationSupport().appendingPathComponent("SoloEdge", isDirectory: true)
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            return Self(fileURL: directory.appendingPathComponent("ledger.soloedge.json"), isDemo: false)
        }
        guard arguments.count == 2, arguments[0] == "--demo-ledger-dir", arguments[1].hasPrefix("/") else {
            throw LedgerLaunchError.invalidArguments
        }
        let parent = temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
        let requested = URL(fileURLWithPath: arguments[1], isDirectory: true).standardizedFileURL
        let directory = requested.resolvingSymlinksInPath().standardizedFileURL
        guard directory.deletingLastPathComponent().path == parent.path,
              requested.lastPathComponent == directory.lastPathComponent,
              directory.lastPathComponent.hasPrefix("soloedge-demo-") else {
            throw LedgerLaunchError.unsafeDemoDirectory
        }
        try requirePrivate(directory, type: .typeDirectory, mode: 0o700)
        let marker = directory.appendingPathComponent(".soloedge-disposable-demo")
        try requirePrivate(marker, type: .typeRegular, mode: 0o600)
        let ledger = directory.appendingPathComponent("ledger.soloedge.json")
        do {
            try requirePrivate(ledger, type: .typeRegular, mode: 0o600)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Empty demo workspaces allow the restore flow to be exercised.
        }
        return Self(fileURL: ledger, isDemo: true)
    }

    private static func requirePrivate(_ url: URL, type: FileAttributeType, mode: Int) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.type] as? FileAttributeType) == type,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == mode else {
            throw LedgerLaunchError.unsafeDemoDirectory
        }
        if type == .typeRegular {
            guard (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else {
                throw LedgerLaunchError.unsafeDemoDirectory
            }
        }
    }
}
