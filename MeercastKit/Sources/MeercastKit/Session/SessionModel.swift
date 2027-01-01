import Foundation
import Observation

@MainActor
@Observable
public final class ActiveSession {
    public let user: SessionUser
    public let userImageURL: URL?
    public let client: JellyfinClient
    public private(set) var queue: QueueContext
    public var currentMedia: CurrentMedia?

    @ObservationIgnored private let persistQueue: (QueueContext) -> Void

    init(
        user: SessionUser,
        userImageURL: URL?,
        client: JellyfinClient,
        queue: QueueContext,
        persistQueue: @escaping (QueueContext) -> Void = { _ in }
    ) {
        self.user = user
        self.userImageURL = userImageURL
        self.client = client
        self.queue = queue
        self.persistQueue = persistQueue
    }

    public func updateQueue(_ update: (inout QueueContext) -> Void) {
        update(&queue)
        persistQueue(queue)
        Log.info(
            "session.queue_updated",
            [
                "lastActiveItemId": queue.lastActiveItemId,
                "recentCompletedItemIdCount": queue.recentCompletedItemIds.count,
                "recentCompletedSeriesIds": queue.recentCompletedSeriesIds,
                "userId": user.id,
            ]
        )
    }
}

@MainActor
@Observable
public final class SessionModel {
    static var restoreErrorMessage: String { String(localized: "Unable to restore the saved Jellyfin session.", bundle: .module) }
    static var saveError: MeercastError { MeercastError(localized: "Unable to securely store the Jellyfin session.") }
    static let recentServerLimit = 5

    public private(set) var session: ActiveSession?
    public private(set) var restoreError: String?
    public private(set) var savedServerUrl: String?
    public private(set) var savedUsers: [SessionUser] = []
    public private(set) var recentServers: [RecentServer] = []

    @ObservationIgnored private let urlSession: URLSession
    @ObservationIgnored private let storage: SessionStorage
    @ObservationIgnored private var persistedStore: PersistedSessionStore?
    @ObservationIgnored private var persistedQueues: [String: QueueContext] = [:]

    public init(
        secureStorage: any SecureStorage = KeychainStorage(),
        defaults: UserDefaults = .standard,
        urlSession: URLSession = .shared
    ) {
        self.storage = SessionStorage(secure: secureStorage, defaults: defaults)
        self.urlSession = urlSession
        recentServers = storage.loadRecentServers()
        restore()
    }

    public func deviceId() throws -> String {
        try loadOrCreateDeviceId(storage.secure)
    }

    public func makeAPI(serverUrl: String, accessToken: String? = nil) throws -> JellyfinAPI {
        try makeAPI(serverUrl: serverUrl, deviceId: try deviceId(), accessToken: accessToken)
    }

    private func makeAPI(serverUrl: String, deviceId: String, accessToken: String? = nil) throws -> JellyfinAPI {
        try JellyfinAPI(
            serverUrl: serverUrl,
            deviceId: deviceId,
            deviceName: JellyfinAPI.currentDeviceName(),
            accessToken: accessToken,
            urlSession: urlSession
        )
    }

    public func isSaved(_ userId: String?) -> Bool {
        savedUsers.contains { $0.id == userId }
    }

    public func rememberServer(url: String, name: String?) {
        let normalizedUrl = (try? normalizeServerUrl(url)) ?? url

        recentServers = Array(
            ([RecentServer(url: normalizedUrl, name: name)] + recentServers.filter { $0.url != normalizedUrl }).prefix(Self.recentServerLimit)
        )
        storage.saveRecentServers(recentServers)
    }

    public func saveAuthenticatedSession(accessToken: String, serverUrl: String, user: SessionUser) throws {
        let normalizedUrl = try normalizeServerUrl(serverUrl)
        let deviceId = try deviceId()
        let isSameServer = persistedStore?.serverUrl == normalizedUrl

        if !isSameServer {
            persistedQueues = [:]
        }

        let userSession = PersistedUserSession(accessToken: accessToken, user: user)
        var users = isSameServer ? persistedStore?.users ?? [:] : [:]

        users[user.id] = userSession

        let store = PersistedSessionStore(serverUrl: normalizedUrl, activeUserId: user.id, users: users)

        try write(store)
        session = try makeSession(store, userSession, deviceId: deviceId)
        Log.info("session.saved_authenticated_user", ["savedUserCount": users.count, "userId": user.id])
    }

    public func activateSavedUser(_ userId: String, profile: PublicUser? = nil) throws {
        let deviceId = try deviceId()

        guard var store = persistedStore, var userSession = store.users[userId] else {
            throw MeercastError(localized: "No saved Jellyfin session exists for this user.")
        }

        if let profile, profile.id == userId {
            userSession.user.name = profile.name ?? userSession.user.name
            userSession.user.imageTag = profile.primaryImageTag
            store.users[userId] = userSession
        }

        store.activeUserId = userId

        try write(store)
        session = try makeSession(store, userSession, deviceId: deviceId)
        Log.info("session.activated_saved_user", ["savedUserCount": store.users.count, "userId": userId])
    }

    public func clearActiveSession() {
        session = nil

        guard var store = persistedStore else {
            Log.info("session.clear_active_without_store")
            return
        }

        store.activeUserId = nil
        publish(store)

        if persistBestEffort(store) {
            Log.info("session.cleared_active", ["savedUserCount": store.users.count])
        }
    }

    public func forgetActiveUser() {
        guard let userId = session?.user.id else {
            return
        }

        session = nil

        guard var store = persistedStore else {
            return
        }

        store.users[userId] = nil
        store.activeUserId = nil
        persistedQueues[userId] = nil
        publish(store)
        storage.saveQueues(serverUrl: store.serverUrl, queues: persistedQueues)

        if persistBestEffort(store) {
            Log.info("session.forgot_active_user", ["savedUserCount": store.users.count, "userId": userId])
        }
    }

    public func clearAllSessions() {
        session = nil
        publish(nil)
        persistedQueues = [:]

        do {
            try storage.clear()
            Log.info("session.cleared_all")
        } catch {
            restoreError = Self.restoreErrorMessage
            Log.error("session.clear_all_failed", ["error": error])
        }
    }

    private func restore() {
        do {
            guard let store = try storage.load() else {
                Log.info("session.restore_empty")
                return
            }

            persistedQueues = storage.loadQueues(serverUrl: store.serverUrl)
            publish(store)

            if let activeUserSession = store.activeUserSession {
                session = try makeSession(store, activeUserSession, deviceId: deviceId())
                Log.info("session.restore_active_user", ["savedUserCount": store.users.count, "userId": activeUserSession.user.id])
            } else {
                Log.info("session.restore_saved_users", ["savedUserCount": store.users.count])
            }
        } catch {
            session = nil
            publish(nil)
            persistedQueues = [:]
            restoreError = Self.restoreErrorMessage
            Log.error("session.restore_failed", ["error": error])
        }
    }

    private func write(_ store: PersistedSessionStore) throws {
        do {
            try storage.save(store)
        } catch {
            restoreError = Self.saveError.message
            Log.error("session.store_write_failed", ["error": error, "savedUserCount": store.users.count])
            throw Self.saveError
        }

        restoreError = nil
        publish(store)
    }

    private func persistBestEffort(_ store: PersistedSessionStore) -> Bool {
        do {
            try storage.save(store)
            restoreError = nil
            return true
        } catch {
            restoreError = Self.saveError.message
            Log.error("session.store_write_failed", ["error": error, "savedUserCount": store.users.count])
            return false
        }
    }

    private func publish(_ store: PersistedSessionStore?) {
        persistedStore = store
        savedServerUrl = store?.serverUrl

        let users = store?.users.values.map(\.user).sorted { ($0.name ?? "", $0.id) < ($1.name ?? "", $1.id) } ?? []

        if users != savedUsers {
            savedUsers = users
        }
    }

    private func makeSession(_ store: PersistedSessionStore, _ userSession: PersistedUserSession, deviceId: String) throws -> ActiveSession {
        let api = try makeAPI(serverUrl: store.serverUrl, deviceId: deviceId, accessToken: userSession.accessToken)
        let userId = userSession.user.id
        let serverUrl = store.serverUrl

        return ActiveSession(
            user: userSession.user,
            userImageURL: api.userImageURL(userId: userSession.user.id, tag: userSession.user.imageTag),
            client: JellyfinClient(api: api, userId: userId),
            queue: persistedQueues[userId] ?? QueueContext()
        ) { [weak self] queue in
            // A session left over from a cleared or replaced server must not
            // write its queue into the current server's document.
            guard let self, persistedStore?.serverUrl == serverUrl else {
                return
            }

            persistedQueues[userId] = queue
            storage.saveQueues(serverUrl: serverUrl, queues: persistedQueues)
        }
    }
}
