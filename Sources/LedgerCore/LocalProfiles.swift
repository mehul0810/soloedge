import Darwin
import Foundation

public enum LocalProfileError: Error, Equatable {
    case invalidName, duplicateName, unavailable
}

/// A profile is an owned directory. Its name is the only profile metadata.
/// Never move the original standalone ledger or put it in a new profile.
public struct LocalProfiles {
    public enum Profile: Hashable, Sendable {
        case original
        case named(String)

        public var title: String {
            switch self {
            case .original: "Existing ledger"
            case .named(let name): name
            }
        }
    }

    private let original: LedgerLaunchLocation
    private var root: URL { original.fileURL.deletingLastPathComponent() }
    private var folder: URL { root.appendingPathComponent("Profiles", isDirectory: true) }

    public init(location: LedgerLaunchLocation) {
        original = location
    }

    public static func name(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters)
            .union(CharacterSet(charactersIn: " .,_-'’&()+"))
        guard value.count <= 50, value.utf8.count <= 180,
              value.rangeOfCharacter(from: .alphanumerics) != nil,
              !value.hasPrefix("."), !value.hasSuffix("."),
              value.unicodeScalars.allSatisfy(allowed.contains),
              value.caseInsensitiveCompare(Profile.original.title) != .orderedSame else {
            throw LocalProfileError.invalidName
        }
        return value
    }

    public func profiles() throws -> [Profile] {
        try checkRoot()
        var result: [Profile] = []
        if try hasOriginal() { result.append(.original) }
        guard try exists(folder) else { return result }
        try requireDirectory(folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            guard (try? Self.name(name)) == name else { continue }
            guard (try? requireDirectory(folder.appendingPathComponent(name))) != nil else { continue }
            result.append(.named(name))
        }
        return result
    }

    public func create(_ input: String) throws -> Profile {
        let name = try Self.name(input)
        guard try !profiles().contains(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw LocalProfileError.duplicateName
        }
        if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { throw LocalProfileError.unavailable }
        try requireDirectory(folder)
        let directory = folder.appendingPathComponent(name, isDirectory: true)
        guard mkdir(directory.path, 0o700) == 0 else {
            throw errno == EEXIST ? LocalProfileError.duplicateName : LocalProfileError.unavailable
        }
        try requireDirectory(directory)
        return .named(name)
    }

    public func location(for profile: Profile) throws -> LedgerLaunchLocation {
        try checkRoot()
        let file: URL
        switch profile {
        case .original:
            guard try hasOriginal() else { throw LocalProfileError.unavailable }
            file = original.fileURL
        case .named(let name):
            guard try Self.name(name) == name else { throw LocalProfileError.invalidName }
            try requireDirectory(folder)
            let directory = folder.appendingPathComponent(name, isDirectory: true)
            try requireDirectory(directory)
            file = directory.appendingPathComponent("ledger.soloedge.json")
        }
        if try exists(file) {
            let a = try FileManager.default.attributesOfItem(atPath: file.path)
            guard a[.type] as? FileAttributeType == .typeRegular,
                  a[.ownerAccountID] as? Int == Int(geteuid()),
                  a[.referenceCount] as? Int == 1,
                  a[.posixPermissions] as? Int == 0o600 else { throw LocalProfileError.unavailable }
        }
        return LedgerLaunchLocation(fileURL: file, isDemo: original.isDemo)
    }

    private func hasOriginal() throws -> Bool {
        if try exists(original.fileURL) { return true }
        return try !RecoveryLibrary(location: original).copies().isEmpty
    }

    private func checkRoot() throws {
        let a = try FileManager.default.attributesOfItem(atPath: root.path)
        guard a[.type] as? FileAttributeType == .typeDirectory,
              a[.ownerAccountID] as? Int == Int(geteuid()),
              let mode = a[.posixPermissions] as? Int, mode & 0o022 == 0 else {
            throw LocalProfileError.unavailable
        }
    }

    private func requireDirectory(_ url: URL) throws {
        let a = try FileManager.default.attributesOfItem(atPath: url.path)
        guard a[.type] as? FileAttributeType == .typeDirectory,
              a[.ownerAccountID] as? Int == Int(geteuid()),
              a[.posixPermissions] as? Int == 0o700 else { throw LocalProfileError.unavailable }
    }

    private func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        guard errno == ENOENT else { throw LocalProfileError.unavailable }
        return false
    }
}
