import AppKit
import LedgerCore
import Observation
import Security

extension UserDefaults {
    // The original command-line executable used its process name as the preferences domain.
    // Keep both launch paths on the same accounting calendar.
    static var soloEdgeAccounting: UserDefaults {
        UserDefaults(suiteName: "SoloEdge") ?? .standard
    }
}

extension LocalProfiles.Profile {
    func root(for location: LedgerLaunchLocation) -> URL {
        let folder = location.fileURL.deletingLastPathComponent()
        return self == .original ? folder : folder.deletingLastPathComponent().deletingLastPathComponent()
    }
}

extension PortableSettings {
    @MainActor
    static func current(zone: TimeZone, month: Int, temporary: Bool) -> Self {
        var result = Self(zone: zone.identifier, fiscalMonth: month)
        if !temporary {
            let defaults = UserDefaults.standard
            result.invoiceStatus = defaults.string(forKey: "invoice.status") ?? "All"
            result.invoiceSort = defaults.string(forKey: "invoices.sort") ?? "date"
            result.ascending = defaults.bool(forKey: "invoices.ascending")
            result.columns = defaults.data(forKey: "invoices.columns")
        }
        return result
    }

    @MainActor
    func apply() {
        guard let timeZone = TimeZone(identifier: zone) else { return }
        AccountingCalendar.select(timeZone, in: .soloEdgeAccounting)
        let defaults = UserDefaults.standard
        defaults.set(fiscalMonth, forKey: "report.startMonth")
        defaults.set(invoiceStatus, forKey: "invoice.status")
        defaults.set(invoiceSort, forKey: "invoices.sort")
        defaults.set(ascending, forKey: "invoices.ascending")
        defaults.set(columns, forKey: "invoices.columns")
    }
}

/// The random key is never placed in app preferences, logs or the sync directory.
private enum RecoveryKey {
    static func item(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.mehulgohil.SoloEdge.local-vault",
         kSecAttrAccount as String: id,
         kSecAttrSynchronizable as String: false]
    }

    static func save(_ key: String) throws -> String {
        let id = UUID().uuidString
        var query = item(id)
        query[kSecAttrLabel as String] = "SoloEdge backup recovery key"
        query[kSecValueData as String] = Data(key.utf8)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw BackupFailure.keychain }
        return id
    }

    static func read(_ id: String) throws -> String {
        var query = item(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let bytes = result as? Data, let key = String(data: bytes, encoding: .utf8) else {
            throw BackupFailure.keychain
        }
        return key
    }
}

enum BackupFailure: Error, LocalizedError {
    case keychain, destination, verify
    var errorDescription: String? {
        switch self {
        case .keychain: "Can’t access the backup key in Keychain. Unlock Keychain or use your saved recovery key."
        case .destination: "Choose distinct backup folders outside SoloEdge’s local data folder. Reconnect any missing drive."
        case .verify: "The new file couldn’t be verified. Keep the previous backup and try again."
        }
    }
}

@MainActor @Observable
final class BackupController {
    private struct Plan: Codable {
        var bookmarks: [Data]
        var keyID: String
        var automatic: Bool
    }

    private static let preference = "backup.plan.v1"
    private let temporary: Bool
    private var plan: Plan?
    private var tokens: [URL: String] = [:]
    private var historyFolder: URL?
    var missingCount: Int { max(0, (plan?.bookmarks.count ?? 0) - destinations.count) }
    private var cachedKey: String?
    private(set) var busy = false
    private(set) var destinations: [URL] = []
    private(set) var status = ""
    private(set) var failed = false
    private(set) var history: [URL] = []
    private(set) var recommended = Set<URL>()
    var automatic: Bool { plan?.automatic == true }
    var hasKey: Bool { plan != nil }

    init(temporary: Bool) {
        self.temporary = temporary
        guard !temporary, let data = UserDefaults.standard.data(forKey: Self.preference) else { return }
        do {
            let saved = try JSONDecoder().decode(Plan.self, from: data)
            guard (1...2).contains(saved.bookmarks.count), UUID(uuidString: saved.keyID) != nil else {
                throw BackupFailure.destination
            }
            plan = saved
            destinations = saved.bookmarks.compactMap { try? resolve($0) }
            if missingCount > 0 { failure(BackupFailure.destination) }
        } catch {
            failure(BackupFailure.destination)
        }
    }

    private func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.isFileURL else { throw BackupFailure.destination }
        return url
    }

    private func persist() {
        if let plan, !temporary, let data = try? JSONEncoder().encode(plan) {
            UserDefaults.standard.set(data, forKey: Self.preference)
        }
    }

    func pause() {
        plan?.automatic = false
        persist()
        status = "Automatic backups paused. Existing files and recovery key are unchanged."
        failed = false
    }

    private func failure(_ error: any Error) {
        status = error is VaultError || error is BackupFailure ? error.localizedDescription :
            "Backup failed. Check available space and each ledger, including recovered copies. Export healthy ledgers separately if any copy is unreadable."
        failed = true
    }

    func configure(folders: [URL], root: URL, newKey: String?, automatic: Bool) throws {
        let paths = folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        let localPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard !busy, (1...2).contains(folders.count), Set(paths).count == paths.count,
              !paths.contains(where: { $0 == localPath || $0.hasPrefix(localPath + "/") }),
              !temporary || !automatic else { throw BackupFailure.destination }
        let bookmarks = try folders.map { try $0.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) }
        let id: String
        if let newKey {
            id = temporary ? UUID().uuidString : try RecoveryKey.save(newKey)
            cachedKey = newKey
        } else if let plan {
            id = plan.keyID
        } else { throw BackupFailure.keychain }
        plan = Plan(bookmarks: bookmarks, keyID: id, automatic: automatic)
        destinations = folders
        tokens = [:]
        historyFolder = nil
        history = []
        recommended = []
        persist()
    }

    func run(root: URL, settings: PortableSettings, manual: Bool) async {
        guard !busy, let plan, manual || plan.automatic else { return }
        busy = true
        defer { busy = false }
        do {
            guard let calendarZone = TimeZone(identifier: settings.zone) else { throw BackupFailure.verify }
            let bytes = try PortableSettings.current(zone: calendarZone, month: settings.fiscalMonth,
                                                     temporary: temporary).encoded()
            let token = try await Task.detached(priority: .utility) { try Vault.changeToken(root: root, settings: bytes) }.value
            var errors = [String]()
            var available = [URL]()
            var written = 0
            for (index, bookmark) in plan.bookmarks.enumerated() {
                do {
                    let folder = try resolve(bookmark)
                    available.append(folder)
                    if !manual && tokens[folder] == token { continue }
                    let key = try cachedKey ?? RecoveryKey.read(plan.keyID)
                    cachedKey = key
                    let result = try await Task.detached(priority: .utility) {
                        let file = try Vault.backup(root: root, settings: bytes, to: folder, key: key)
                        let verified = try Vault.open(file, key: key)
                        guard verified.settings == bytes else { throw BackupFailure.verify }
                        return file
                    }.value
                    tokens[folder] = token
                    written += 1
                    if historyFolder?.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path {
                        history.append(result)
                        history.sort { $0.lastPathComponent > $1.lastPathComponent }
                        recommended = Vault.retained(history)
                    }
                } catch {
                    errors.append("Folder \(index + 1) · " + ((error is VaultError || error is BackupFailure)
                        ? error.localizedDescription : "Check folder access and all source ledgers. An invalid copy blocks backup. Export healthy ledgers separately."))
                }
            }
            if available != destinations { destinations = available }
            if !errors.isEmpty {
                status = errors.joined(separator: "\n")
                failed = true
            } else if written > 0 || failed {
                status = "Verified locally · " + Date.now.formatted(date: .abbreviated, time: .shortened)
                failed = false
            }
        } catch { failure(error) }
    }

    func inspect(_ folder: URL) async {
        guard !busy else { return }
        historyFolder = folder
        history = []
        recommended = []
        busy = true
        defer { busy = false }
        do {
            let files = try await Task.detached(priority: .utility) { try Vault.snapshots(in: folder) }.value
            history = files
            recommended = Vault.retained(files)
        } catch { failure(error) }
    }
}
