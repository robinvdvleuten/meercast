import Foundation
import Synchronization
import Testing

@testable import MeercastKit

@MainActor
@Suite struct ServerSetupModelTests {
    let mock = MockJellyfin()
    let fixture = SessionFixture()

    init() {
        mock.on("GET", "/System/Info/Public", json: ["ServerName": "Home", "Version": "10.11.0"])
        mock.on("GET", "/Users/Public", json: [["Id": "user-1", "Name": "Robin"], ["Id": "user-2", "Name": "Sam"]])
        mock.on("GET", "/QuickConnect/Enabled", json: true)
        mock.on("POST", "/QuickConnect/Initiate", json: ["Code": "123456", "Secret": "secret"])
        mock.on("POST", "/Sessions/Logout") { _ in .noContent }
    }

    private func setup(
        _ sessions: SessionModel,
        timeout: Duration = .seconds(60),
        now: Date = Date(timeIntervalSinceReferenceDate: 1_000)
    ) -> ServerSetupModel {
        let clock = Mutex(ContinuousClock.now)

        return ServerSetupModel(
            sessions: sessions,
            pollInterval: .seconds(2),
            pollTimeout: timeout,
            now: { now },
            monotonicNow: { clock.withLock { $0 } },
            sleep: { duration in
                try Task.checkCancellation()
                clock.withLock { $0 += duration }
                await Task.yield()
                try Task.checkCancellation()
            }
        )
    }

    /// Authorizes the Quick Connect request on the second poll.
    private func authorize(as user: [String: Any], accessToken: String? = "new-token") {
        let polls = Mutex(0)

        mock.on("GET", "/QuickConnect/Connect") { _ in
            .json([
                "Authenticated": polls.withLock { count in
                    count += 1
                    return count >= 2
                }
            ])
        }
        mock.on("POST", "/Users/AuthenticateWithQuickConnect", json: ["AccessToken": accessToken as Any, "User": user])
    }

    @Test func loadsPublicUsersForAServer() async {
        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)

        #expect(model.status == .serverReady)
        #expect(model.connectedServer?.details.serverName == "Home")
        #expect(model.connectedServer?.users.map(\.name) == ["Robin", "Sam"])
    }

    @Test func showsValidationForABlankServerUrl() async {
        let model = setup(fixture.sessions())

        await model.connect(to: "  ")

        #expect(model.status == .failed)
        #expect(model.message == "Enter a Jellyfin server URL.")
        #expect(model.canEditServer)
    }

    @Test func showsConnectionFailures() async {
        mock.on("GET", "/Users/Public") { _ in MockJellyfin.Response(status: 503) }

        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)

        #expect(model.status == .failed)
        #expect(model.message == "The Jellyfin server returned an error (503).")
    }

    @Test func failsBeforeDiscoveryWhenTheDeviceIdCannotLoad() async {
        fixture.storage.failReads = true

        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)

        #expect(model.message == "Unable to load the Jellyfin device identity.")
        #expect(mock.requests.isEmpty)
    }

    @Test func authorizesAnUnsavedUserWithQuickConnect() async throws {
        authorize(as: ["Id": "user-1", "Name": "Robin", "PrimaryImageTag": "photo"])

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))

        #expect(model.status == .quickConnectPending)
        #expect(model.quickConnect?.code == "123456")

        await eventually { model.status == .authenticated }

        #expect(sessions.session?.user == SessionUser(id: "user-1", name: "Robin", imageTag: "photo"))
        #expect(fixture.storedSession?["activeUserId"] as? String == "user-1")
        #expect(mock.requests("POST", "/Users/AuthenticateWithQuickConnect").first?.json["Secret"] as? String == "secret")
    }

    @Test func cancelsPollingAndReturnsToTheUserList() async {
        mock.on("GET", "/QuickConnect/Connect", json: ["Authenticated": false])

        let sleepCalls = Mutex(0)
        let sleepCancelled = Mutex(false)
        let model = ServerSetupModel(
            sessions: fixture.sessions(),
            pollInterval: .seconds(2),
            pollTimeout: .seconds(60),
            sleep: { _ in
                let call = sleepCalls.withLock { count in
                    count += 1
                    return count
                }

                if call == 1 {
                    return
                }

                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    sleepCancelled.withLock { $0 = true }
                    throw error
                }
            }
        )

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { sleepCalls.withLock { $0 } >= 2 }

        let pollsBeforeCancel = mock.requests("GET", "/QuickConnect/Connect").count

        model.cancelQuickConnect()
        await eventually { sleepCancelled.withLock { $0 } }

        #expect(model.status == .serverReady)
        #expect(model.quickConnect == nil)
        #expect(mock.requests("GET", "/QuickConnect/Connect").count == pollsBeforeCancel)
    }

    @Test func ignoresRepeatProfilePressesWhileQuickConnectStarts() async {
        let gate = DispatchSemaphore(value: 0)
        let entered = Mutex(false)

        mock.on("POST", "/QuickConnect/Initiate") { _ in
            entered.withLock { $0 = true }
            gate.wait()
            return .json(["Code": "123456", "Secret": "secret"])
        }
        mock.on("GET", "/QuickConnect/Connect", json: ["Authenticated": false])

        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)

        let first = Task { await model.select(PublicUser(id: "user-1", name: "Robin")) }

        await eventually { entered.withLock { $0 } }

        await model.select(PublicUser(id: "user-1", name: "Robin"))
        gate.signal()
        await first.value

        #expect(mock.requests("POST", "/QuickConnect/Initiate").count == 1)
        model.stopPolling()
    }

    @Test func timesOutAfterThePollingWindow() async {
        mock.on("GET", "/QuickConnect/Connect", json: ["Authenticated": false])

        let model = setup(fixture.sessions(), timeout: .seconds(6))

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { model.status == .failed }

        #expect(model.message == "Quick Connect timed out. Start a new code and try again.")
    }

    @Test func rejectsAndRevokesQuickConnectForAnotherUser() async {
        authorize(as: ["Id": "user-2", "Name": "Sam"], accessToken: "wrong-user-token")

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { model.status == .failed }

        #expect(model.message == "Quick Connect was authorized as Sam, not Robin.")
        #expect(sessions.session == nil)
        #expect(mock.requests("POST", "/Sessions/Logout").first?.headers["Authorization"]?.contains("wrong-user-token") == true)
    }

    @Test func failsWhenJellyfinReturnsNoAccessToken() async {
        authorize(as: ["Id": "user-1", "Name": "Robin"], accessToken: nil)

        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { model.status == .failed }

        #expect(model.message == "Jellyfin did not return an access token.")
    }

    @Test func revokesTheTokenWhenTheSessionCannotBeStored() async throws {
        authorize(as: ["Id": "user-1", "Name": "Robin"])

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.connect(to: mock.serverUrl)
        _ = try sessions.deviceId()
        fixture.storage.failWrites = true
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { model.status == .failed }

        #expect(model.message == "Unable to securely store the Jellyfin session.")
        #expect(mock.requests("POST", "/Sessions/Logout").count == 1)
    }

    @Test func showsQuickConnectStartErrors() async {
        mock.on("GET", "/QuickConnect/Enabled", json: false)

        let model = setup(fixture.sessions())

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))

        #expect(model.status == .failed)
        #expect(model.message == "Quick Connect is not enabled on this server.")
    }

    @Test func reconnectsToTheSavedServerAndActivatesSavedUsersWithoutQuickConnect() async {
        fixture.seed(serverUrl: mock.serverUrl, activeUserId: nil)

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.reconnectSavedServerIfNeeded()

        #expect(model.status == .serverReady)
        #expect(sessions.isSaved("user-1"))
        #expect(!sessions.isSaved("user-2"))

        await model.select(PublicUser(id: "user-1", name: "Robin"))

        #expect(model.status == .authenticated)
        #expect(sessions.session?.user.id == "user-1")
        #expect(mock.requests("POST", "/QuickConnect/Initiate").isEmpty)
    }

    @Test func addsAQuickConnectUserWithoutDeletingSavedUsers() async {
        fixture.seed(serverUrl: mock.serverUrl, activeUserId: nil)
        authorize(as: ["Id": "user-2", "Name": "Sam"])

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.reconnectSavedServerIfNeeded()
        await model.select(PublicUser(id: "user-2", name: "Sam"))
        await eventually { model.status == .authenticated }

        #expect(sessions.savedUsers.map(\.id) == ["user-1", "user-2"])
    }

    @Test func changeServerClearsStoredSessions() async {
        fixture.seed(serverUrl: mock.serverUrl, activeUserId: nil)

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.reconnectSavedServerIfNeeded()
        model.editServer()

        #expect(model.status == .editingServer)
        #expect(sessions.savedUsers.isEmpty)
        #expect(fixture.storedSession == nil)
    }

    @Test func remembersConnectedServersAcrossChangeServer() async throws {
        let sessions = fixture.sessions()
        let model = setup(sessions)
        let recent = RecentServer(url: try normalizeServerUrl(mock.serverUrl), name: "Home")

        await model.connect(to: "  \(mock.serverUrl)/ ")
        model.editServer()

        #expect(sessions.recentServers == [recent])
        #expect(fixture.sessions().recentServers == [recent])
    }

    @Test func doesNotRememberServersThatFailToConnect() async {
        mock.on("GET", "/Users/Public") { _ in MockJellyfin.Response(status: 503) }

        let sessions = fixture.sessions()

        await setup(sessions).connect(to: mock.serverUrl)

        #expect(sessions.recentServers.isEmpty)
    }

    @Test func exposesWhenTheQuickConnectCodeExpires() async {
        mock.on("GET", "/QuickConnect/Connect", json: ["Authenticated": false])

        let fixedNow = Date(timeIntervalSinceReferenceDate: 10_000)
        let model = setup(fixture.sessions(), timeout: .seconds(300), now: fixedNow)

        await model.connect(to: mock.serverUrl)
        await model.select(PublicUser(id: "user-1", name: "Robin"))

        #expect(model.quickConnectExpiresAt == fixedNow.addingTimeInterval(300))

        model.cancelQuickConnect()

        #expect(model.quickConnectExpiresAt == nil)
    }

    @Test func excludesRecentServersFromAvailableDiscoveredServers() async {
        let sessions = fixture.sessions()

        sessions.rememberServer(url: "http://192.0.2.10:8096", name: "Living room")

        let duplicate = DiscoveredServer(id: "server-1", name: "Living room", address: "http://192.0.2.10:8096/")
        let fresh = DiscoveredServer(id: "server-2", name: "Office", address: "http://192.0.2.11:8096")
        let model = ServerSetupModel(sessions: sessions) { DiscoveryResult(servers: [duplicate, fresh]) }

        await model.discoverServers()

        #expect(model.availableDiscoveredServers == [fresh])
    }

    @Test func persistsTheNormalizedServerUrlWhenAuthenticating() async {
        authorize(as: ["Id": "user-1", "Name": "Robin"])

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.connect(to: "  \(mock.serverUrl)/ ")
        await model.select(PublicUser(id: "user-1", name: "Robin"))
        await eventually { model.status == .authenticated }

        #expect(sessions.savedServerUrl == mock.serverUrl)
    }

    @Test func publishesDiscoveredServers() async {
        let server = DiscoveredServer(id: "server-1", name: "Living room", address: "http://192.0.2.10:8096")
        let model = ServerSetupModel(sessions: fixture.sessions()) { DiscoveryResult(servers: [server]) }

        await model.discoverServers()

        #expect(model.discoveredServers == [server])
        #expect(model.isDiscoveryAvailable)
        #expect(!model.isDiscovering)
    }

    @Test func hidesNetworkDiscoveryWhenSearchingIsUnavailable() async {
        let model = ServerSetupModel(sessions: fixture.sessions()) { .unavailable }

        #expect(model.isDiscoveryAvailable)

        await model.discoverServers()

        #expect(!model.isDiscoveryAvailable)
        #expect(model.discoveredServers.isEmpty)
    }

    @Test func findingNothingKeepsDiscoveryAvailable() async {
        let model = ServerSetupModel(sessions: fixture.sessions()) { DiscoveryResult() }

        await model.discoverServers()

        #expect(model.isDiscoveryAvailable)
        #expect(model.discoveredServers.isEmpty)
    }

    @Test func reconnectingToTheSavedServerKeepsSavedUsers() async {
        fixture.seed(serverUrl: mock.serverUrl, activeUserId: nil)
        mock.on("GET", "/Users/Public") { _ in MockJellyfin.Response(status: 503) }

        let sessions = fixture.sessions()
        let model = setup(sessions)

        await model.reconnectSavedServerIfNeeded()
        #expect(model.status == .failed)

        mock.on("GET", "/Users/Public", json: [["Id": "user-1", "Name": "Robin"]])
        await model.connect(to: "\(mock.serverUrl)/")

        #expect(model.status == .serverReady)
        #expect(sessions.isSaved("user-1"))
    }

    @Test func connectingToAnotherServerClearsSavedUsers() async {
        fixture.seed(serverUrl: "https://other.example.test", activeUserId: nil)

        let sessions = fixture.sessions()

        await setup(sessions).connect(to: mock.serverUrl)

        #expect(sessions.savedUsers.isEmpty)
        #expect(fixture.storedSession == nil)
    }
}
