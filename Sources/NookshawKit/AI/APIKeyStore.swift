import Foundation
#if canImport(Security)
import Security
#endif

/// Where a cloud provider's API key is kept: only the Keychain in the app (`KeychainKeyStore`), never settings, logs
/// or the index. Reading it is the last step before a cloud request goes out, so with AI off, or local only, it's
/// never read.
public protocol APIKeyStore: Sendable {
    func key(for provider: AIProviderKind) throws -> String?
    func save(_ key: String, for provider: AIProviderKind) throws
    func delete(for provider: AIProviderKind) throws
    /// Whether a key is saved, without reading it (Settings shows "Saved" and Remove from this).
    func hasKey(for provider: AIProviderKind) throws -> Bool
}

extension APIKeyStore {
    public func hasKey(for provider: AIProviderKind) throws -> Bool { try key(for: provider) != nil }
}

public enum APIKeyError: Error, CustomStringConvertible, Equatable {
    case keychain(Int32)
    case unsupported

    // Only the status: never the key.
    public var description: String {
        switch self {
        case .keychain(let status): "Keychain error \(status)"
        case .unsupported: "no Keychain on this system"
        }
    }
}

#if canImport(Security)
/// A generic password per provider: service `com.spb722.Nookshaw.ai` (tests pass their own), account the provider.
public struct KeychainKeyStore: APIKeyStore {
    public static let defaultService = "com.spb722.Nookshaw.ai"
    public let service: String

    public init(service: String = KeychainKeyStore.defaultService) {
        self.service = service
    }

    private func query(_ provider: AIProviderKind) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: provider.rawValue]
    }

    public func key(for provider: AIProviderKind) throws -> String? {
        var query = query(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw APIKeyError.keychain(status) }
        return String(data: data, encoding: .utf8)
    }

    /// Attributes only: the key itself isn't read.
    public func hasKey(for provider: AIProviderKind) throws -> Bool {
        var query = query(provider)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw APIKeyError.keychain(status) }
        return true
    }

    /// Replaces what was there; an empty key deletes it.
    public func save(_ key: String, for provider: AIProviderKind) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return try delete(for: provider) }
        let data = Data(key.utf8)
        let status = SecItemUpdate(query(provider) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(provider)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrLabel as String] = "Nookshaw \(provider.title) API key"
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw APIKeyError.keychain(added) }
        } else if status != errSecSuccess {
            throw APIKeyError.keychain(status)
        }
    }

    public func delete(for provider: AIProviderKind) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw APIKeyError.keychain(status) }
    }
}
#endif
