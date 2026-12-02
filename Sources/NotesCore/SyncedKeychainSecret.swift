import Foundation
import Security

/// An iCloud Keychain password with migration from the app's original local keychain item.
public struct SyncedKeychainSecret {
    struct Client {
        var read: ([String: Any]) -> (OSStatus, Data?)
        var add: ([String: Any]) -> OSStatus
        var update: ([String: Any], [String: Any]) -> OSStatus
        var delete: ([String: Any]) -> OSStatus

        static var system: Self {
            Self(read: { query in
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                return (status, result as? Data)
            }, add: { SecItemAdd($0 as CFDictionary, nil) },
                 update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
                 delete: { SecItemDelete($0 as CFDictionary) })
        }
    }

    private let service: String
    private let account: String
    private let accessGroup: String
    private let client: Client

    public init(service: String, account: String, accessGroup: String) {
        self.init(service: service, account: account, accessGroup: accessGroup, client: .system)
    }

    init(service: String, account: String, accessGroup: String, client: Client) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.client = client
    }

    private var legacyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private var syncedQuery: [String: Any] {
        var query = legacyQuery
        query[kSecAttrSynchronizable as String] = true
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrAccessGroup as String] = accessGroup
        return query
    }

    private func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return client.read(query)
    }

    private func attributes(_ data: Data) -> [String: Any] {
        // ThisDeviceOnly accessibility classes cannot synchronize through iCloud Keychain.
        [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
    }

    private func insert(_ data: Data) -> OSStatus {
        client.add(syncedQuery.merging(attributes(data)) { _, new in new })
    }

    public func load() throws -> Data? {
        let (status, data) = read(syncedQuery)
        if status == errSecSuccess {
            guard let data else { throw Failure() }
            _ = client.delete(legacyQuery)
            return data.isEmpty ? nil : data
        }
        guard status == errSecItemNotFound else { throw Failure() }
        let (legacyStatus, legacy) = read(legacyQuery)
        if legacyStatus == errSecItemNotFound { return nil }
        guard legacyStatus == errSecSuccess, let legacy else { throw Failure() }
        // Insert, never upsert: a key arriving from another device during migration wins.
        switch insert(legacy) {
        case errSecSuccess:
            _ = client.delete(legacyQuery)
            return legacy.isEmpty ? nil : legacy
        case errSecDuplicateItem:
            let (winnerStatus, winner) = read(syncedQuery)
            guard winnerStatus == errSecSuccess, let winner else { return legacy }
            _ = client.delete(legacyQuery)
            return winner.isEmpty ? nil : winner
        default:
            // Keep using the existing key locally and retry migration on the next load.
            return legacy.isEmpty ? nil : legacy
        }
    }

    public func save(_ data: Data?) throws {
        // A synchronized empty value represents deletion. Keeping it prevents an older local
        // key on another device from being migrated back after the user removes the shared key.
        let value = data ?? Data()
        var status = client.update(syncedQuery, attributes(value))
        if status == errSecItemNotFound {
            status = insert(value)
            if status == errSecDuplicateItem { status = client.update(syncedQuery, attributes(value)) }
        }
        guard status == errSecSuccess else { throw Failure() }
        _ = client.delete(legacyQuery)
    }

    private struct Failure: LocalizedError {
        var errorDescription: String? { "Keychain is unavailable." }
    }
}
