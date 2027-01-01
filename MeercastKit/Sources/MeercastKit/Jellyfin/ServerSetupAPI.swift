import Foundation

public struct ServerDetails: Decodable, Equatable, Sendable {
    public var serverName: String?
    public var version: String?

    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case version = "Version"
    }
}

public struct QuickConnectSession: Equatable, Sendable {
    public var code: String
    public var secret: String
}

public struct QuickConnectAuthResult: Decodable, Sendable {
    public var accessToken: String?
    public var user: PublicUser?

    enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
    }
}

extension JellyfinAPI {
    public func serverDetails() async throws -> ServerDetails {
        try await get("/System/Info/Public")
    }

    public func publicUsers() async throws -> [PublicUser] {
        try await get("/Users/Public")
    }

    public func userImageURL(userId: String?, tag: String?) -> URL? {
        guard let userId, let tag else {
            return nil
        }

        var query = Query()

        query.add("userId", userId)
        query.add("tag", tag)

        return optionalURL("/UserImage", query: query.items)
    }

    public func startQuickConnect() async throws -> QuickConnectSession {
        let isEnabled: Bool = try await get("/QuickConnect/Enabled")

        guard isEnabled else {
            throw MeercastError(localized: "Quick Connect is not enabled on this server.")
        }

        let result: QuickConnectResult = try await post("/QuickConnect/Initiate")

        guard let code = result.code, !code.isEmpty, let secret = result.secret, !secret.isEmpty else {
            throw MeercastError(localized: "The server did not return a Quick Connect code.")
        }

        return QuickConnectSession(code: code, secret: secret)
    }

    public func isQuickConnectAuthorized(secret: String) async throws -> Bool {
        let result: QuickConnectResult = try await get(
            "/QuickConnect/Connect",
            query: [URLQueryItem(name: "secret", value: secret)]
        )

        return result.authenticated == true
    }

    public func authenticateQuickConnect(secret: String) async throws -> QuickConnectAuthResult {
        try await post(
            "/Users/AuthenticateWithQuickConnect",
            body: QuickConnectDto(secret: secret)
        )
    }

    public func revokeAccessToken(_ accessToken: String?) async {
        guard let accessToken, !accessToken.isEmpty else {
            return
        }

        do {
            try await withAccessToken(accessToken).post("/Sessions/Logout")
            Log.info("jellyfin.session_revoked")
        } catch {
            Log.warn("jellyfin.session_revoke_failed", ["error": error])
        }
    }
}
