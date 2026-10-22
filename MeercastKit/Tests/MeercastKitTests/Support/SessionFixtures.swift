import Foundation
import Testing

@testable import MeercastKit

struct SessionFixture {
    let storage = MemorySecureStorage()
    let defaults = makeDefaults()

    var storedSession: [String: Any]? {
        storage.json(SessionStorage.sessionKey)
    }

    var storedQueues: [String: Any]? {
        defaults.data(forKey: SessionStorage.queuesKey).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func seed(
        serverUrl: String,
        activeUserId: String? = "user-1",
        users: [(id: String, name: String)] = [("user-1", "Robin")],
        queues: [String: QueueContext] = [:]
    ) {
        storage.setJSON(
            [
                "schemaVersion": 1,
                "serverUrl": serverUrl,
                "activeUserId": activeUserId as Any,
                "users": Dictionary(
                    uniqueKeysWithValues: users.map { user in
                        (user.id, ["accessToken": "token-\(user.id)", "user": ["id": user.id, "name": user.name]])
                    }
                ),
            ],
            forKey: SessionStorage.sessionKey
        )

        if !queues.isEmpty {
            let queueJSON = Dictionary(uniqueKeysWithValues: queues.map { ($0.key, try! JSONSerialization.jsonObject(with: JSONEncoder().encode($0.value))) })

            defaults.set(try! JSONSerialization.data(withJSONObject: ["serverUrl": serverUrl, "queues": queueJSON]), forKey: SessionStorage.queuesKey)
        }
    }

    @MainActor
    func sessions() -> SessionModel {
        SessionModel(secureStorage: storage, defaults: defaults, urlSession: MockJellyfin.urlSession)
    }
}

/// Waits for main-actor state driven by background work (polling, network).
@MainActor
func eventually(timeout: Duration = .seconds(3), _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let deadline = ContinuousClock.now + timeout

    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Condition was not met in time", sourceLocation: sourceLocation)
            return
        }

        try? await Task.sleep(for: .milliseconds(5))
    }
}
