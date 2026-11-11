import Foundation
import Security

/// Secret key-value storage. Production uses the Keychain; tests inject an
/// in-memory store so they never touch the developer's keychain.
public protocol SecureStorage: Sendable {
    func data(forKey key: String) throws -> Data?
    func setData(_ data: Data, forKey key: String) throws
    func removeData(forKey key: String) throws
}

public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: OSStatus

    /// "Keychain error -34018: A required entitlement isn't present."
    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String?

        return ["Keychain error \(status)", message].compactMap(\.self).joined(separator: ": ")
    }
}

public struct KeychainStorage: SecureStorage {
    private let service: String

    public init(service: String = "com.meercast") {
        self.service = service
    }

    public func data(forKey key: String) throws -> Data? {
        var query = baseQuery(key)

        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            return result as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    public func setData(_ data: Data, forKey key: String) throws {
        let updateStatus = SecItemUpdate(baseQuery(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary)

        if updateStatus == errSecSuccess {
            return
        }

        guard updateStatus == errSecItemNotFound else {
            throw KeychainError(status: updateStatus)
        }

        var query = baseQuery(key)

        query[kSecValueData as String] = data
        // Readable while locked after first unlock, so AirPlay playback that
        // continues on a locked device can still report playstate.
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(query as CFDictionary, nil)

        guard addStatus == errSecSuccess else {
            throw KeychainError(status: addStatus)
        }
    }

    public func removeData(forKey key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)

        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }
}

let deviceIdStorageKey = "meercast.jellyfin.deviceId"

/// The stable Jellyfin `DeviceId` for this app install. It lives under its
/// own key so clearing server sessions never changes the device identity.
/// There is no per-launch fallback: if the identity cannot be stored, setup
/// fails rather than registering an unstable device with Jellyfin.
func loadOrCreateDeviceId(_ storage: any SecureStorage) throws -> String {
    do {
        if let data = try storage.data(forKey: deviceIdStorageKey), let deviceId = String(data: data, encoding: .utf8), !deviceId.isEmpty {
            return deviceId
        }

        let deviceId = UUID().uuidString

        try storage.setData(Data(deviceId.utf8), forKey: deviceIdStorageKey)

        return deviceId
    } catch {
        throw MeercastError(String(localized: "Unable to load the Jellyfin device identity.", bundle: .module))
    }
}
