import Foundation

public struct SessionUser: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    public var imageTag: String?

    public init(id: String, name: String?, imageTag: String? = nil) {
        self.id = id
        self.name = name
        self.imageTag = imageTag
    }
}

public struct QueueContext: Codable, Equatable, Sendable {
    public var lastActiveItemId: String?
    public var recentCompletedItemIds: [String] = []
    public var recentCompletedSeriesIds: [String] = []

    public init(lastActiveItemId: String? = nil, recentCompletedItemIds: [String] = [], recentCompletedSeriesIds: [String] = []) {
        self.lastActiveItemId = lastActiveItemId
        self.recentCompletedItemIds = recentCompletedItemIds
        self.recentCompletedSeriesIds = recentCompletedSeriesIds
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        lastActiveItemId = try container.decodeIfPresent(String.self, forKey: .lastActiveItemId)
        recentCompletedItemIds = try container.decodeIfPresent([String].self, forKey: .recentCompletedItemIds) ?? []
        recentCompletedSeriesIds = try container.decodeIfPresent([String].self, forKey: .recentCompletedSeriesIds) ?? []
    }
}

public struct RecentServer: Codable, Hashable, Identifiable, Sendable {
    public var url: String
    public var name: String?

    public var id: String { url }

    public init(url: String, name: String?) {
        self.url = url
        self.name = name
    }
}

struct PersistedUserSession: Codable, Equatable {
    var accessToken: String
    var user: SessionUser
}

struct PersistedSessionStore: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var serverUrl: String
    var activeUserId: String?
    var users: [String: PersistedUserSession]

    var activeUserSession: PersistedUserSession? {
        activeUserId.flatMap { users[$0] }
    }

    var isValid: Bool {
        schemaVersion == Self.currentSchemaVersion
            && !serverUrl.isEmpty
            && users.allSatisfy { userId, session in
                !userId.isEmpty && session.user.id == userId && !session.accessToken.isEmpty
            }
    }
}

private struct PersistedQueueStore: Codable {
    var serverUrl: String
    var queues: [String: QueueContext]
}

@MainActor
final class SessionStorage {
    nonisolated static let sessionKey = "meercast.jellyfin.session"
    nonisolated static let queuesKey = "meercast.jellyfin.queues"
    nonisolated static let recentServersKey = "meercast.jellyfin.recentServers"

    let secure: any SecureStorage
    private let defaults: UserDefaults

    init(secure: any SecureStorage, defaults: UserDefaults) {
        self.secure = secure
        self.defaults = defaults
    }

    func load() throws -> PersistedSessionStore? {
        guard let data = try secure.data(forKey: Self.sessionKey) else {
            return nil
        }

        guard let store = try? JSONDecoder().decode(PersistedSessionStore.self, from: data), store.isValid else {
            try secure.removeData(forKey: Self.sessionKey)
            Log.warn("session.restore_invalid_store_deleted")
            return nil
        }

        return store
    }

    func save(_ store: PersistedSessionStore) throws {
        try secure.setData(try JSONEncoder().encode(store), forKey: Self.sessionKey)
    }

    func loadQueues(serverUrl: String) -> [String: QueueContext] {
        guard let data = defaults.data(forKey: Self.queuesKey) else {
            return [:]
        }

        guard let store = try? JSONDecoder().decode(PersistedQueueStore.self, from: data) else {
            defaults.removeObject(forKey: Self.queuesKey)
            Log.warn("session.queue_store_invalid_deleted")
            return [:]
        }

        return store.serverUrl == serverUrl ? store.queues : [:]
    }

    func saveQueues(serverUrl: String, queues: [String: QueueContext]) {
        do {
            defaults.set(try JSONEncoder().encode(PersistedQueueStore(serverUrl: serverUrl, queues: queues)), forKey: Self.queuesKey)
        } catch {
            Log.warn("session.queue_store_write_failed", ["error": error])
        }
    }

    func loadRecentServers() -> [RecentServer] {
        guard let data = defaults.data(forKey: Self.recentServersKey) else {
            return []
        }

        guard let servers = try? JSONDecoder().decode([RecentServer].self, from: data) else {
            defaults.removeObject(forKey: Self.recentServersKey)
            Log.warn("session.recent_servers_invalid_deleted")
            return []
        }

        return servers
    }

    func saveRecentServers(_ servers: [RecentServer]) {
        do {
            defaults.set(try JSONEncoder().encode(servers), forKey: Self.recentServersKey)
        } catch {
            Log.warn("session.recent_servers_write_failed", ["error": error])
        }
    }

    func clear() throws {
        defaults.removeObject(forKey: Self.queuesKey)
        try secure.removeData(forKey: Self.sessionKey)
    }
}
