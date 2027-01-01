import Foundation
import Security

public protocol SecureStorage: Sendable {
    func data(forKey key: String) throws -> Data?
    func setData(_ data: Data, forKey key: String) throws
    func removeData(forKey key: String) throws
}

public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible, LogDescribableError {
    public let status: OSStatus

    /// Security's own message for the status follows the device's language,
    /// so logs use the numeric code instead.
    public var description: String { "Keychain error \(status)" }
    var logDescription: String { description }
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
        // Readable from the first unlock after a restart on, so a read never
        // depends on the device being unlocked at that moment.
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

/// Stable app-install `DeviceId`; kept under its own key so clearing server
/// sessions never registers a duplicate device with Jellyfin.
func loadOrCreateDeviceId(_ storage: any SecureStorage) throws -> String {
    do {
        if let data = try storage.data(forKey: deviceIdStorageKey), let deviceId = String(data: data, encoding: .utf8), !deviceId.isEmpty {
            return deviceId
        }

        let deviceId = UUID().uuidString

        try storage.setData(Data(deviceId.utf8), forKey: deviceIdStorageKey)

        return deviceId
    } catch {
        throw MeercastError(localized: "Unable to load the Jellyfin device identity.")
    }
}
