import Foundation
import Security

public protocol SecretStoring: AnyObject {
    func read(account: String) throws -> String?
    func write(account: String, value: String) throws
    func delete(account: String) throws
}

public enum CredentialAccount: String, CaseIterable, Sendable {
    case barkDeviceKey = "push.barkDeviceKey"
    case gotifyAppToken = "push.gotifyAppToken"
}

public enum CredentialMigrationResult: Equatable, Sendable {
    case alreadyMigrated
    case migrated
    case keptLegacy(String)
}

public final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    private var values: [String: String] = [:]
    public var failWrites = false
    public var failReads = false
    public var corruptReadback = false

    public init() {}

    public func read(account: String) throws -> String? {
        if failReads { throw CredentialStoreError.unavailable }
        if corruptReadback, let value = values[account] { return value + "-mismatch" }
        return values[account]
    }

    public func write(account: String, value: String) throws {
        if failWrites { throw CredentialStoreError.unavailable }
        values[account] = value
    }

    public func delete(account: String) throws {
        values.removeValue(forKey: account)
    }
}

public enum CredentialStoreError: Error, Equatable {
    case unavailable
    case readbackMismatch
}

public final class KeychainSecretStore: SecretStoring, @unchecked Sendable {
    public static let service = "dev.a5580.DeviceBatteryBar.credentials"

    public init() {}

    public func read(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw CredentialStoreError.unavailable
        }
        return String(data: data, encoding: .utf8)
    }

    public func write(account: String, value: String) throws {
        try delete(account: account)
        let payload = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account,
            kSecValueData as String: payload,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw CredentialStoreError.unavailable }
    }

    public func delete(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.unavailable
        }
    }
}

public enum CredentialMigrator {
    public static let migratedFlag = "push.credentialsMigratedToKeychain"

    /// Copy legacy UserDefaults secrets into the secret store. Defaults are
    /// cleared only after a successful write and matching read-back.
    @discardableResult
    public static func migrate(
        defaults: UserDefaults,
        store: SecretStoring
    ) -> CredentialMigrationResult {
        if defaults.bool(forKey: migratedFlag) {
            return .alreadyMigrated
        }

        var pendingClear: [String] = []
        for account in CredentialAccount.allCases {
            let legacy = defaults.string(forKey: account.rawValue)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            do {
                if let existing = try store.read(account: account.rawValue), !existing.isEmpty {
                    if !legacy.isEmpty && existing != legacy {
                        // Prefer the already stored secret; keep defaults until confirmed.
                    }
                    pendingClear.append(account.rawValue)
                    continue
                }
                if legacy.isEmpty {
                    pendingClear.append(account.rawValue)
                    continue
                }
                try store.write(account: account.rawValue, value: legacy)
                let readback = try store.read(account: account.rawValue)
                guard readback == legacy else {
                    return .keptLegacy("钥匙串回读不一致，已保留原配置")
                }
                pendingClear.append(account.rawValue)
            } catch {
                return .keptLegacy("钥匙串不可用，已保留原配置")
            }
        }

        for key in pendingClear {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: migratedFlag)
        return .migrated
    }
}

public enum DiagnosticRedaction {
    public static func redact(_ text: String) -> String {
        var result = text
        let patterns = [
            #"(?i)(key|token|authorization)=([^&\s]+)"#,
            #"https?://[^\s]+"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "<redacted>")
            }
        }
        return result
    }
}
