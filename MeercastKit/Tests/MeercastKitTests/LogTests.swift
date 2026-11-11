import Foundation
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
                == "event accessToken=[redacted] serverUrl=[redacted] itemId=1234...90 recentSeriesIds=[abcd...gh,[redacted]] count=3 missing=null error=HTTP 401"
        )
    }

    @Test func mapsErrorsToUserFacingMessages() {
        #expect(errorMessage(JellyfinHTTPError(status: 404)) == "The Jellyfin server could not find the requested item.")
        #expect(errorMessage(JellyfinHTTPError(status: 400)) == "The Jellyfin server rejected the request (400).")
        #expect(errorMessage(MeercastError("Shown as-is.")) == "Shown as-is.")
        #expect(errorMessage(CancellationError(), fallback: "Fallback") == "Fallback")
    }

    @Test func explainsWhyPlainHttpWasBlocked() {
        #expect(
            errorMessage(URLError(.appTransportSecurityRequiresSecureConnection))
                == "This server address needs https. Plain http only works for IP addresses, .local names and single-word hostnames.")
        #expect(errorMessage(URLError(.timedOut)) == URLError(.timedOut).localizedDescription)
    }

    @Test func logsKeychainStatusesAndDecodingPathsInsteadOfUnknownErrors() throws {
        struct Payload: Decodable {
            var items: [Int]
        }

        let decodingError = try #require(throws: DecodingError.self) {
            try JSONDecoder().decode(Payload.self, from: Data(#"{"items":[1,"secret-value"]}"#.utf8))
        }

        #expect(
            Log.format("event", ["error": KeychainError(status: -25300)])
                == "event error=Keychain error -25300: The specified item could not be found in the keychain.")
        #expect(Log.format("event", ["error": decodingError]) == "event error=Unexpected type at items.Index 1")
        #expect(Log.format("event", ["error": CancellationError()]) == "event error=Cancelled")
        #expect(Log.format("event", ["error": URLError(.timedOut)]) == "event error=NSURLErrorDomain error -1001")
        #expect(Log.format("event", ["error": NoTaggedMediaError()]) == "event error=No tagged media")
        #expect(Log.format("event", ["error": MeercastError(localized: "Unable to start playback.")]) == "event error=Unable to start playback.")
        #expect(Log.format("event", ["error": CocoaError(.fileNoSuchFile)]) == "event error=NSCocoaErrorDomain error 4")
    }
}
