import CryptoKit
import Darwin
import Foundation
import LedgerCore
import Security

/// Only a provider's preferred account label participates in backup. All other
/// connection data is supplied at fetch time or kept in the local Mac keychain.
struct ProviderConnection {
    let ledgerURL: URL
    let provider: PaymentProvider
    let account: String

    private var folder: URL { ledgerURL.deletingLastPathComponent() }
    private var settings: URL { folder.appendingPathComponent("providers.json") }

    private func labels() throws -> [String: String] {
        let fd = Darwin.open(settings.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return [:] }
            throw ProviderError.unavailable
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0 else { throw ProviderError.unavailable }
        let data = try file.read(upToCount: 4097) ?? Data()
        try ProviderSettings.validate(data)
        return try JSONDecoder().decode([String: String].self, from: data)
    }

    func preferredLabel() throws -> String? { try labels()[provider.rawValue] }

    func saveLabel() throws {
        var preferred = try labels()
        preferred[provider.rawValue] = account
        let data = try JSONEncoder().encode(preferred)
        try ProviderSettings.validate(data)
        let temp = folder.appendingPathComponent(".provider-" + UUID().uuidString)
        let fd = Darwin.open(temp.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProviderError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); try? FileManager.default.removeItem(at: temp) }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard Darwin.rename(temp.path, settings.path) == 0 else { throw ProviderError.unavailable }
    }

    struct Login: Codable {
        let credential: String
        let identifier: String
        let balance: String
        let currency: String
    }

    private func item() throws -> [String: Any] {
        guard ProviderSettings.valid(account) else { throw ProviderError.invalidLabel }
        // A restored profile with the same name must not silently reuse a credential.
        let info = try FileManager.default.attributesOfItem(atPath: folder.path)
        guard let inode = info[.systemFileNumber] as? NSNumber,
              let device = info[.systemNumber] as? NSNumber,
              let created = info[.creationDate] as? Date else { throw ProviderError.unavailable }
        let parts = [folder.path, device.stringValue, inode.stringValue, String(created.timeIntervalSince1970),
                     provider.rawValue, account]
        let key = Data(SHA256.hash(data: try JSONEncoder().encode(parts))).base64EncodedString()
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.mehulgohil.SoloEdge.read.\(provider.rawValue)",
                kSecAttrAccount as String: key,
                kSecAttrSynchronizable as String: false]
    }

    func saveLogin(_ login: Login) throws {
        var query = try item()
        query[kSecValueData as String] = try JSONEncoder().encode(login)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw ProviderError.unavailable }
    }

    func readLogin() throws -> Login {
        var query = try item()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            throw ProviderError.unavailable
        }
        return try JSONDecoder().decode(Login.self, from: data)
    }

    func disconnect() throws {
        guard SecItemDelete(try item() as CFDictionary) == errSecSuccess else { throw ProviderError.unavailable }
    }
}
