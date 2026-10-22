import Foundation

public struct SessionUser: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    /// Profile photo cache tag, refreshed whenever the user is picked.
    public var imageTag: String?

    public init(id: String, name: String?, imageTag: String? = nil) {
        self.id = id
        self.name = name
        self.imageTag = imageTag
    }
}

/// Lightweight per-user queue context. Never current media, full queues,
/// playback URLs, positions, or artwork.
public struct QueueContext: Codable, Equatable, Sendable {
    /// A hint only: startup re-validates it against Jellyfin.
    public var lastActiveItemId: String?
    /// Most-recent-first, written on natural end only.
    public var recentCompletedItemIds: [String] = []
    /// Most-recent-first, written on natural end only.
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

/// A server this device connected to, offered again on setup.
public struct RecentServer: Codable, Hashable, Identifiable, Sendable {
    /// The normalized server URL.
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

/// One server at a time, many saved users keyed by user id, and the active
/// user id stored separately from the user records.
struct PersistedSessionStore: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion = currentSchemaVersion
    var serverUrl: String
    var activeUserId: String?
    var users: [String: PersistedUserSession]

    var activeUserSession: PersistedUserSession? {
        activeUserId.flatMap { users[$0] }
    }

    /// Invariants a decoded payload must satisfy before it is trusted.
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

enum SessionStoreLoadResult: Equatable {
    case empty
    case invalid
    case loaded(PersistedSessionStore)
}

/// All session IO. Auth lives in secure storage; queue context is not
/// secret, changes far more often than tokens, and lives in `UserDefaults`
/// as one server-scoped document. Every caller is on the main actor, so
/// read-modify-write cycles can never interleave.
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

    /// Corrupt, invalid, or unsupported-version payloads are deleted so the
    /// app lands on setup instead of failing every launch.
    func load() throws -> SessionStoreLoadResult {
        guard let data = try secure.data(forKey: Self.sessionKey) else {
            return .empty
        }

        guard let store = try? JSONDecoder().decode(PersistedSessionStore.self, from: data), store.isValid else {
            try secure.removeData(forKey: Self.sessionKey)
            Log.warn("session.restore_invalid_store_deleted")
            return .invalid
        }

        return .loaded(store)
    }

    func save(_ store: PersistedSessionStore) throws {
        try secure.setData(try JSONEncoder().encode(store), forKey: Self.sessionKey)
    }

    /// Per-user queue context for `serverUrl`; empty when absent or when it
    /// belongs to another server.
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

    /// Queue context is a lightweight hint; a lost write never breaks auth
    /// or playback, so failures are logged, never thrown.
    func saveQueues(serverUrl: String, queues: [String: QueueContext]) {
        do {
            defaults.set(try JSONEncoder().encode(PersistedQueueStore(serverUrl: serverUrl, queues: queues)), forKey: Self.queuesKey)
        } catch {
            Log.warn("session.queue_store_write_failed", ["error": error])
        }
    }

    /// Recently used servers, most recent first; empty when absent or
    /// unreadable.
    func loadRecentServers() -> [RecentServer] {
        defaults.data(forKey: Self.recentServersKey).flatMap { try? JSONDecoder().decode([RecentServer].self, from: $0) } ?? []
    }

    func saveRecentServers(_ servers: [RecentServer]) {
        do {
            defaults.set(try JSONEncoder().encode(servers), forKey: Self.recentServersKey)
        } catch {
            Log.warn("session.recent_servers_write_failed", ["error": error])
        }
    }

    /// Deletes the session store and all queue context. The device id and
    /// recent servers are deliberately kept.
    func clear() throws {
        defaults.removeObject(forKey: Self.queuesKey)
        try secure.removeData(forKey: Self.sessionKey)
    }
}
