import Foundation
import Observation

@MainActor
@Observable
public final class ServerSetupModel {
    public enum Status: Equatable, Sendable {
        case editingServer
        case loadingServer
        case serverReady
        case quickConnectPending
        case authenticated
        case failed
    }

    public struct ConnectedServer: Sendable {
        public var api: JellyfinAPI
        public var details: ServerDetails
        public var users: [PublicUser]

        public var serverUrl: String { api.baseURL.absoluteString }
    }

    public private(set) var status = Status.editingServer
    public private(set) var serverUrl = ""
    public private(set) var connectedServer: ConnectedServer?
    public private(set) var selectedUser: PublicUser?
    public private(set) var quickConnect: QuickConnectSession?
    public private(set) var quickConnectExpiresAt: Date?
    public private(set) var discoveredServers: [DiscoveredServer] = []
    public private(set) var isDiscovering = false
    public private(set) var isDiscoveryAvailable = true
    public private(set) var message: String?

    public var canEditServer: Bool {
        status == .editingServer || status == .failed
    }

    public var availableDiscoveredServers: [DiscoveredServer] {
        discoveredServers.filter { server in
            !sessions.recentServers.contains { isSameServer($0.url, server.address) }
        }
    }

    @ObservationIgnored private let sessions: SessionModel
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let pollTimeout: Duration
    @ObservationIgnored private let discover: @Sendable () async -> DiscoveryResult
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var isStartingQuickConnect = false
    @ObservationIgnored private var hasReconnectedSavedServer = false

    public init(
        sessions: SessionModel,
        pollInterval: Duration = .seconds(2),
        pollTimeout: Duration = .seconds(5 * 60),
        discover: @escaping @Sendable () async -> DiscoveryResult = { await ServerDiscovery.discover() },
        now: @escaping @Sendable () -> Date = Date.init,
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.sessions = sessions
        self.pollInterval = pollInterval
        self.pollTimeout = pollTimeout
        self.discover = discover
        self.now = now
        self.monotonicNow = monotonicNow
        self.sleep = sleep
    }

    public func discoverServers() async {
        guard !isDiscovering else {
            return
        }

        isDiscovering = true

        let result = await discover()

        discoveredServers = result.servers
        isDiscoveryAvailable = result.isAvailable
        isDiscovering = false
    }

    public func reconnectSavedServerIfNeeded() async {
        guard !hasReconnectedSavedServer, sessions.session == nil, let savedServerUrl = sessions.savedServerUrl else {
            return
        }

        hasReconnectedSavedServer = true
        await connect(to: savedServerUrl)
    }

    public func connect(to serverUrl: String) async {
        guard status != .loadingServer else {
            return
        }

        stopPolling()

        let isSavedServer = sessions.savedServerUrl.map { isSameServer($0, serverUrl) } ?? false

        if isSavedServer {
            sessions.clearActiveSession()
        } else {
            sessions.clearAllSessions()
        }

        self.serverUrl = serverUrl
        resetConnection(status: .loadingServer)
        Log.info("setup.connect_started", ["isSavedServer": isSavedServer])

        do {
            let api = try sessions.makeAPI(serverUrl: serverUrl)

            async let details = api.serverDetails()
            async let users = api.publicUsers()

            let server = ConnectedServer(api: api, details: try await details, users: try await users)

            connectedServer = server
            status = .serverReady
            sessions.rememberServer(url: server.serverUrl, name: server.details.serverName)
            Log.info("setup.connect_succeeded", ["publicUserCount": server.users.count])
        } catch {
            Log.error("setup.connect_failed", ["error": error])
            fail(errorMessage(error, fallback: String(localized: "Unable to reach the Jellyfin server.", bundle: .module)))
        }
    }

    public func select(_ user: PublicUser) async {
        guard status == .serverReady, !isStartingQuickConnect, let connectedServer else {
            return
        }

        selectedUser = user

        if let userId = user.id, sessions.isSaved(userId) {
            Log.info("setup.saved_user_selected", ["userId": userId])

            do {
                try sessions.activateSavedUser(userId, profile: user)
                status = .authenticated
            } catch {
                Log.error("setup.saved_user_activation_failed", ["error": error, "userId": userId])
                fail(errorMessage(error, fallback: String(localized: "Unable to activate the saved Jellyfin session.", bundle: .module)))
            }

            return
        }

        isStartingQuickConnect = true
        defer { isStartingQuickConnect = false }

        stopPolling()
        message = nil
        Log.info("quick_connect.start_requested", ["userId": user.id])

        do {
            let quickConnect = try await connectedServer.api.startQuickConnect()

            guard self.connectedServer?.serverUrl == connectedServer.serverUrl, status == .serverReady else {
                return
            }

            self.quickConnect = quickConnect
            quickConnectExpiresAt = now().addingTimeInterval(pollTimeout / .seconds(1))
            status = .quickConnectPending
            Log.info("quick_connect.started", ["userId": user.id])
            pollTask = Task { [weak self] in
                await self?.pollQuickConnect(connectedServer, secret: quickConnect.secret, expectedUser: user)
            }
        } catch {
            Log.error("quick_connect.start_failed", ["error": error, "userId": user.id])
            fail(errorMessage(error, fallback: String(localized: "Unable to start Quick Connect.", bundle: .module)))
        }
    }

    public func cancelQuickConnect() {
        stopPolling()
        quickConnect = nil
        quickConnectExpiresAt = nil
        status = .serverReady
        message = nil
        Log.info("quick_connect.cancelled")
    }

    public func editServer() {
        stopPolling()
        sessions.clearAllSessions()
        resetConnection(status: .editingServer)
        Log.info("setup.change_server")
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func resetConnection(status: Status) {
        self.status = status
        connectedServer = nil
        selectedUser = nil
        quickConnect = nil
        quickConnectExpiresAt = nil
        message = nil
    }

    private func isSameServer(_ lhs: String, _ rhs: String) -> Bool {
        guard let lhs = try? normalizeServerUrl(lhs), let rhs = try? normalizeServerUrl(rhs) else {
            return false
        }

        return lhs == rhs
    }

    private func fail(_ message: String) {
        stopPolling()
        sessions.clearActiveSession()
        status = .failed
        self.message = message
    }

    private func pollQuickConnect(_ server: ConnectedServer, secret: String, expectedUser: PublicUser) async {
        let deadline = monotonicNow() + pollTimeout

        while !Task.isCancelled {
            do {
                try await sleep(pollInterval)
            } catch {
                return
            }

            if monotonicNow() >= deadline {
                Log.warn("quick_connect.timeout", ["userId": expectedUser.id])
                fail(String(localized: "Quick Connect timed out. Start a new code and try again.", bundle: .module))
                return
            }

            do {
                guard try await server.api.isQuickConnectAuthorized(secret: secret) else {
                    guard !Task.isCancelled else {
                        return
                    }

                    Log.info("quick_connect.poll_pending", ["userId": expectedUser.id])
                    continue
                }

                guard !Task.isCancelled else {
                    return
                }

                let result = try await server.api.authenticateQuickConnect(secret: secret)

                guard !Task.isCancelled else {
                    await server.api.revokeAccessToken(result.accessToken)
                    return
                }

                await complete(server, result: result, expectedUser: expectedUser)
                return
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                Log.error("quick_connect.failed", ["error": error, "userId": expectedUser.id])
                fail(errorMessage(error, fallback: String(localized: "Quick Connect failed.", bundle: .module)))
                return
            }
        }
    }

    /// Quick Connect is a device login in Jellyfin, not scoped to a public user,
    /// so reject tokens authorized as a different account.
    private func complete(_ server: ConnectedServer, result: QuickConnectAuthResult, expectedUser: PublicUser) async {
        guard let user = result.user, let userId = user.id, userId == expectedUser.id else {
            await server.api.revokeAccessToken(result.accessToken)
            Log.warn("quick_connect.user_mismatch", ["authenticatedUserId": result.user?.id, "expectedUserId": expectedUser.id])
            let authorized = result.user?.name ?? String(localized: "another user", bundle: .module)
            let expected = expectedUser.name ?? String(localized: "the selected user", bundle: .module)

            fail(String(localized: "Quick Connect was authorized as \(authorized), not \(expected).", bundle: .module))
            return
        }

        guard let accessToken = result.accessToken, !accessToken.isEmpty else {
            Log.error("quick_connect.missing_access_token", ["userId": userId])
            fail(String(localized: "Jellyfin did not return an access token.", bundle: .module))
            return
        }

        do {
            Log.info("quick_connect.authenticated", ["userId": userId])
            try sessions.saveAuthenticatedSession(
                accessToken: accessToken,
                serverUrl: server.serverUrl,
                user: SessionUser(id: userId, name: user.name, imageTag: user.primaryImageTag)
            )
        } catch {
            await server.api.revokeAccessToken(accessToken)
            Log.error("quick_connect.session_save_failed", ["error": error, "userId": userId])
            fail(errorMessage(error, fallback: SessionModel.saveError.message))
            return
        }

        pollTask = nil
        status = .authenticated
        message = nil
    }
}
