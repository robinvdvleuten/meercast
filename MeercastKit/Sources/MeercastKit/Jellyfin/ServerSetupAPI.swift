import Foundation

public struct ServerDetails: Equatable, Sendable {
    public var serverName: String?
    public var version: String?
}

public struct QuickConnectSession: Equatable, Sendable {
    public var code: String
    public var secret: String
}

public struct QuickConnectAuthResult: Sendable {
    public var accessToken: String?
    public var user: PublicUser?
}

/// Unauthenticated setup calls: public discovery and the Quick Connect
/// device-login flow.
extension JellyfinAPI {
    public func serverDetails() async throws -> ServerDetails {
        let info: ServerInfo = try await get("/System/Info/Public")

        return ServerDetails(serverName: info.serverName, version: info.version)
    }

    public func publicUsers() async throws -> [PublicUser] {
        try await get("/Users/Public")
    }

    /// The user's profile photo, or `nil` when they have none.
    public func userImageURL(userId: String?, tag: String?) -> URL? {
        guard let userId, let tag else {
            return nil
        }

        var query = Query()

        query.add("userId", userId)
        query.add("tag", tag)

        return url("/UserImage", query: query.items)
    }

    public func startQuickConnect() async throws -> QuickConnectSession {
        let isEnabled: Bool = try await get("/QuickConnect/Enabled")

        guard isEnabled else {
            throw MeercastError(String(localized: "Quick Connect is not enabled on this server.", bundle: .module))
        }

        let result: QuickConnectResult = try await post("/QuickConnect/Initiate")

        guard let code = result.code, !code.isEmpty, let secret = result.secret, !secret.isEmpty else {
            throw MeercastError(String(localized: "The server did not return a Quick Connect code.", bundle: .module))
        }

        return QuickConnectSession(code: code, secret: secret)
    }

    /// Whether the Quick Connect request has been authorized yet.
    public func isQuickConnectAuthorized(secret: String) async throws -> Bool {
        let result: QuickConnectResult = try await get(
            "/QuickConnect/Connect",
            query: [URLQueryItem(name: "secret", value: secret)]
        )

        return result.authenticated == true
    }

    public func authenticateQuickConnect(secret: String) async throws -> QuickConnectAuthResult {
        let result: AuthenticationResult = try await post(
            "/Users/AuthenticateWithQuickConnect",
            body: QuickConnectDto(secret: secret)
        )

        return QuickConnectAuthResult(accessToken: result.accessToken, user: result.user)
    }

    /// Revokes an access token server-side (`/Sessions/Logout`). Quick
    /// Connect authentication never stores the token on this api, so it is
    /// applied just for the revocation call. Best-effort: failures are
    /// logged, never thrown.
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
