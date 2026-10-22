import Testing

@testable import MeercastKit

@Suite struct LogTests {
    @Test func redactsSecretsUrlsAndFullIds() {
        let line = Log.format(
            "event",
            [
                "accessToken": "secret-token",
                "serverUrl": "https://jellyfin.example.test",
                "itemId": "1234567890",
                "recentSeriesIds": ["abcdefgh", "short"],
                "count": 3,
                "missing": nil,
                "error": JellyfinHTTPError(status: 401),
            ]
        )

        #expect(
            line
                == "event accessToken=[redacted] serverUrl=[redacted] itemId=1234...90 recentSeriesIds=[abcd...gh,[redacted]] count=3 missing=null error=The Jellyfin session is no longer valid. Sign in again."
        )
    }

    @Test func mapsErrorsToUserFacingMessages() {
        #expect(errorMessage(JellyfinHTTPError(status: 404)) == "The Jellyfin server could not find the requested item.")
        #expect(errorMessage(JellyfinHTTPError(status: 400)) == "The Jellyfin server rejected the request (400).")
        #expect(errorMessage(MeercastError("Shown as-is.")) == "Shown as-is.")
        #expect(errorMessage(CancellationError(), fallback: "Fallback") == "Fallback")
    }
}
