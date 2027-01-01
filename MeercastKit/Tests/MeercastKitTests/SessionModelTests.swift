import Foundation
import Testing

@testable import MeercastKit

@MainActor
@Suite struct SessionModelTests {
    let fixture = SessionFixture()
    let serverUrl = "https://jellyfin.example.test"

    @Test func restoresTheActiveUserAndTheirQueueContext() {
        fixture.seed(
            serverUrl: serverUrl,
            users: [("user-1", "Robin"), ("user-2", "Sam")],
            queues: ["user-1": QueueContext(lastActiveItemId: "item-9", recentCompletedSeriesIds: ["show-1"])]
        )

        let sessions = fixture.sessions()

        #expect(sessions.session?.user == SessionUser(id: "user-1", name: "Robin"))
        #expect(sessions.session?.queue == QueueContext(lastActiveItemId: "item-9", recentCompletedSeriesIds: ["show-1"]))
        #expect(sessions.session?.client.userId == "user-1")
        #expect(sessions.savedServerUrl == serverUrl)
        #expect(sessions.savedUsers.map(\.id) == ["user-1", "user-2"])
        #expect(sessions.restoreError == nil)
    }

    @Test func restoresSavedUsersWithoutAnActiveUser() {
        fixture.seed(serverUrl: serverUrl, activeUserId: nil)

        let sessions = fixture.sessions()

        #expect(sessions.session == nil)
        #expect(sessions.savedUsers.map(\.id) == ["user-1"])
    }

    @Test(arguments: [
        "{not json", #"{"schemaVersion":2,"serverUrl":"x","activeUserId":null,"users":{}}"#, #"{"serverUrl":"x","activeUserId":null,"users":{}}"#,
    ])
    func deletesCorruptOrUnsupportedStores(payload: String) {
        fixture.storage.setRaw(payload, forKey: SessionStorage.sessionKey)

        let sessions = fixture.sessions()

        #expect(sessions.session == nil)
        #expect(sessions.savedServerUrl == nil)
        #expect(fixture.storedSession == nil)
    }

    @Test func deletesStoresWhoseUserMapKeyDoesNotMatchTheUserId() {
        fixture.storage.setJSON(
            ["schemaVersion": 1, "serverUrl": serverUrl, "activeUserId": "user-1", "users": ["user-1": ["accessToken": "t", "user": ["id": "user-2"]]]],
            forKey: SessionStorage.sessionKey
        )

        #expect(fixture.sessions().session == nil)
        #expect(fixture.storedSession == nil)
    }

    @Test func forgetsOnlyTheActiveUserWhoseTokenStoppedWorking() throws {
        fixture.seed(
            serverUrl: serverUrl,
            users: [("user-1", "Robin"), ("user-2", "Sam")],
            queues: ["user-1": QueueContext(lastActiveItemId: "item-1"), "user-2": QueueContext(lastActiveItemId: "item-2")]
        )

        let sessions = fixture.sessions()

        sessions.forgetActiveUser()

        let stored = try #require(fixture.storedSession)
        let queues = try #require(fixture.storedQueues?["queues"] as? [String: Any])

        #expect(sessions.session == nil)
        #expect(sessions.savedServerUrl == serverUrl)
        #expect(sessions.savedUsers.map(\.id) == ["user-2"])
        #expect((stored["users"] as? [String: Any])?.keys.sorted() == ["user-2"])
        #expect(stored["activeUserId"] == nil || stored["activeUserId"] is NSNull)
        #expect(queues.keys.sorted() == ["user-2"])
    }

    @Test func surfacesARestoreErrorWhenSecureStorageCannotBeRead() {
        fixture.seed(serverUrl: serverUrl)
        fixture.storage.failReads = true

        let sessions = fixture.sessions()

        #expect(sessions.session == nil)
        #expect(sessions.restoreError == "Unable to restore the saved Jellyfin session.")
    }

    @Test func ignoresQueueContextPersistedForAnotherServer() {
        fixture.seed(serverUrl: "https://other.example.test", queues: ["user-1": QueueContext(lastActiveItemId: "stale")])
        fixture.seed(serverUrl: serverUrl)

        #expect(fixture.sessions().session?.queue == QueueContext())
    }

    @Test func deletesAnInvalidQueueDocument() {
        fixture.seed(serverUrl: serverUrl)
        fixture.defaults.set(Data("nope".utf8), forKey: SessionStorage.queuesKey)

        #expect(fixture.sessions().session?.queue == QueueContext())
        #expect(fixture.defaults.data(forKey: SessionStorage.queuesKey) == nil)
    }

    @Test func savesAnAuthenticatedUserAlongsideSavedUsersOfTheSameServer() throws {
        fixture.seed(serverUrl: serverUrl, activeUserId: nil)

        let sessions = fixture.sessions()

        try sessions.saveAuthenticatedSession(accessToken: "new-token", serverUrl: serverUrl, user: SessionUser(id: "user-2", name: "Sam"))

        let stored = try #require(fixture.storedSession)
        let users = try #require(stored["users"] as? [String: [String: Any]])

        #expect(stored["activeUserId"] as? String == "user-2")
        #expect(stored["schemaVersion"] as? Int == 1)
        #expect(Set(users.keys) == ["user-1", "user-2"])
        #expect(users["user-2"]?["accessToken"] as? String == "new-token")
        #expect(sessions.session?.user.id == "user-2")
        #expect(sessions.savedUsers.map(\.id) == ["user-1", "user-2"])
    }

    @Test func replacesSavedUsersWhenAuthenticatingAgainstAnotherServer() throws {
        fixture.seed(serverUrl: serverUrl)

        let sessions = fixture.sessions()

        try sessions.saveAuthenticatedSession(accessToken: "t", serverUrl: "https://new.example.test", user: SessionUser(id: "user-9", name: nil))

        #expect(fixture.storedSession?["serverUrl"] as? String == "https://new.example.test")
        #expect(sessions.savedUsers.map(\.id) == ["user-9"])
    }

    @Test func surfacesSecureStorageWriteFailures() {
        let sessions = fixture.sessions()

        fixture.storage.failWrites = true

        #expect(throws: MeercastError("Unable to load the Jellyfin device identity.")) {
            try sessions.saveAuthenticatedSession(accessToken: "t", serverUrl: serverUrl, user: SessionUser(id: "u", name: nil))
        }
        #expect(sessions.session == nil)
    }

    @Test func surfacesSessionStoreWriteFailures() throws {
        let sessions = fixture.sessions()

        _ = try sessions.deviceId()
        fixture.storage.failWrites = true

        #expect(throws: MeercastError("Unable to securely store the Jellyfin session.")) {
            try sessions.saveAuthenticatedSession(accessToken: "t", serverUrl: serverUrl, user: SessionUser(id: "u", name: nil))
        }
        #expect(sessions.restoreError == "Unable to securely store the Jellyfin session.")
        #expect(sessions.session == nil)
    }

    @Test func activatesASavedUserWithoutReauthenticating() throws {
        fixture.seed(serverUrl: serverUrl, activeUserId: nil, users: [("user-1", "Robin"), ("user-2", "Sam")])

        let sessions = fixture.sessions()

        try sessions.activateSavedUser("user-2")

        #expect(sessions.session?.user.id == "user-2")
        #expect(fixture.storedSession?["activeUserId"] as? String == "user-2")
        #expect(throws: MeercastError("No saved Jellyfin session exists for this user.")) { try sessions.activateSavedUser("unknown") }
    }

    @Test func refreshesASavedUsersNameAndPhotoWhenActivated() throws {
        fixture.seed(serverUrl: serverUrl, activeUserId: nil)

        let sessions = fixture.sessions()

        try sessions.activateSavedUser("user-1", profile: PublicUser(id: "user-1", name: "Robin V", primaryImageTag: "new-photo"))

        let stored = try #require((fixture.storedSession?["users"] as? [String: [String: Any]])?["user-1"]?["user"] as? [String: Any])

        #expect(stored["name"] as? String == "Robin V")
        #expect(stored["imageTag"] as? String == "new-photo")
        #expect(sessions.session?.userImageURL?.absoluteString == "\(serverUrl)/UserImage?userId=user-1&tag=new-photo")
    }

    @Test func switchUserClearsTheActiveSessionButKeepsSavedUsers() {
        fixture.seed(serverUrl: serverUrl)

        let sessions = fixture.sessions()

        sessions.session?.currentMedia = CurrentMedia(itemId: "item", title: "Item")
        sessions.clearActiveSession()

        #expect(sessions.session == nil)
        #expect(sessions.savedUsers.map(\.id) == ["user-1"])
        #expect(fixture.storedSession?["activeUserId"] is NSNull || fixture.storedSession?["activeUserId"] == nil)
        #expect((fixture.storedSession?["users"] as? [String: Any])?.keys.contains("user-1") == true)
    }

    @Test func changeServerClearsEverythingExceptTheDeviceId() throws {
        fixture.seed(serverUrl: serverUrl, queues: ["user-1": QueueContext(lastActiveItemId: "item")])

        let sessions = fixture.sessions()
        let deviceId = try sessions.deviceId()

        sessions.clearAllSessions()

        #expect(sessions.session == nil)
        #expect(sessions.savedUsers.isEmpty)
        #expect(sessions.savedServerUrl == nil)
        #expect(fixture.storedSession == nil)
        #expect(fixture.storedQueues == nil)
        #expect(try sessions.deviceId() == deviceId)
    }

    @Test func persistsQueueUpdatesAsAServerScopedDocument() throws {
        fixture.seed(serverUrl: serverUrl)

        let sessions = fixture.sessions()
        let session = try #require(sessions.session)

        session.updateQueue { $0.recentCompletedItemIds = ["a"] }
        session.updateQueue { $0.lastActiveItemId = "b" }

        let stored = try #require(fixture.storedQueues)
        let queue = try #require((stored["queues"] as? [String: [String: Any]])?["user-1"])

        #expect(stored["serverUrl"] as? String == serverUrl)
        #expect(queue["recentCompletedItemIds"] as? [String] == ["a"])
        #expect(queue["lastActiveItemId"] as? String == "b")
        #expect(fixture.sessions().session?.queue == QueueContext(lastActiveItemId: "b", recentCompletedItemIds: ["a"]))
    }

    @Test func keepsAStableDeviceIdAcrossLaunches() throws {
        let first = try fixture.sessions().deviceId()

        #expect(try fixture.sessions().deviceId() == first)
        #expect(!first.isEmpty)
    }

    @Test func keepsTheFiveMostRecentServersWithoutDuplicates() {
        let sessions = fixture.sessions()

        for index in 1...6 {
            sessions.rememberServer(url: "https://server-\(index).test", name: "Server \(index)")
        }

        sessions.rememberServer(url: "https://server-3.test", name: "Renamed")

        #expect(sessions.recentServers.map(\.url) == (["https://server-3.test"] + [6, 5, 4, 2].map { "https://server-\($0).test" }))
        #expect(sessions.recentServers.first?.name == "Renamed")
        #expect(fixture.sessions().recentServers == sessions.recentServers)
    }

    @Test func forgetActiveUserUpdatesInMemoryStateEvenWhenStorageFails() {
        fixture.seed(serverUrl: serverUrl, users: [("user-1", "Robin"), ("user-2", "Sam")])

        let sessions = fixture.sessions()

        fixture.storage.failWrites = true
        sessions.forgetActiveUser()

        #expect(sessions.session == nil)
        #expect(sessions.savedUsers.map(\.id) == ["user-2"])
        #expect(sessions.restoreError == "Unable to securely store the Jellyfin session.")
    }

    @Test func deletesCorruptRecentServersData() {
        fixture.defaults.set(Data("nope".utf8), forKey: SessionStorage.recentServersKey)

        #expect(fixture.sessions().recentServers.isEmpty)
        #expect(fixture.defaults.data(forKey: SessionStorage.recentServersKey) == nil)
    }
}
