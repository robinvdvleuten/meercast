import Foundation
import Synchronization
import Testing

@testable import MeercastKit

private func playbackInfo() -> [String: Any] {
    [
        "MediaSources": [["Id": "media-source-1", "TranscodingUrl": "/videos/item-1/master.m3u8?ApiKey=server-key"]],
        "PlaySessionId": "play-session-1",
    ]
}

private func media(_ itemId: String = "item-1", seriesId: String? = nil) -> CurrentMedia {
    CurrentMedia(itemId: itemId, seriesId: seriesId, title: itemId)
}

/// Routes the meercast `/Items` requests by purpose: the random tagged queue
/// page, single-item lookups by id, and tagged-series eligibility checks.
private func routeItems(
    _ mock: MockJellyfin,
    queue: [[String: Any]] = [],
    queueStatus: Int = 200,
    lookup: [[String: Any]] = [],
    taggedSeries: [String] = []
) {
    let queueResponse = MockJellyfin.Response.json(items(queue), status: queueStatus)
    let lookupData = try! JSONSerialization.data(withJSONObject: lookup)

    mock.on("GET", "/Items") { request in
        if request.values("includeItemTypes") == ["Series"] {
            let ids = Set(request.values("ids"))

            return .json(items(taggedSeries.filter(ids.contains).map { ["Id": $0, "Type": "Series", "Tags": ["meercast"]] }))
        }

        if !request.values("ids").isEmpty {
            let lookup = try! JSONSerialization.jsonObject(with: lookupData) as! [[String: Any]]
            let ids = Set(request.values("ids"))

            return .json(items(lookup.filter { ids.contains($0["Id"] as! String) }))
        }

        return queueResponse
    }
}

@Suite struct ServerUrlTests {
    @Test func normalizesUserEnteredServerUrls() throws {
        #expect(try normalizeServerUrl("  HTTPS://Demo.Jellyfin.ORG/stable/  ") == "https://demo.jellyfin.org/stable")
        #expect(try normalizeServerUrl("jellyfin.local") == "https://jellyfin.local")
        #expect(try normalizeServerUrl("192.0.2.10:8096") == "https://192.0.2.10:8096")
        #expect(try normalizeServerUrl("http://192.0.2.10:8096") == "http://192.0.2.10:8096")
    }

    @Test func rejectsEmptyNonHttpAndUnparseableUrls() {
        #expect(throws: MeercastError("Enter a Jellyfin server URL.")) { try normalizeServerUrl("   ") }
        #expect(throws: MeercastError("The Jellyfin server URL must start with http:// or https://.")) { try normalizeServerUrl("ftp://jellyfin.local") }
        #expect(throws: MeercastError("Enter a valid Jellyfin server URL.")) { try normalizeServerUrl("https://jelly fin") }
    }
}

@Suite struct ServerSetupAPITests {
    let mock = MockJellyfin()

    @Test func fetchesPublicServerDetailsAndUsers() async throws {
        mock.on("GET", "/System/Info/Public", json: ["ServerName": "Home", "Version": "10.11.0", "Id": "server"])
        mock.on("GET", "/Users/Public", json: [["Id": "user-1", "Name": "Robin"]])

        #expect(try await mock.api().serverDetails() == ServerDetails(serverName: "Home", version: "10.11.0"))
        #expect(try await mock.api().publicUsers() == [PublicUser(id: "user-1", name: "Robin")])
    }

    @Test func decodesProfilePhotoTagsAndBuildsTheirUrls() async throws {
        mock.on("GET", "/Users/Public", json: [["Id": "user-1", "Name": "Robin", "PrimaryImageTag": "photo-tag"], ["Id": "user-2", "Name": "Sam"]])

        let users = try await mock.api().publicUsers()

        #expect(users.map(\.primaryImageTag) == ["photo-tag", nil])
        #expect(mock.api().userImageURL(userId: "user-1", tag: "photo-tag")?.absoluteString == "\(mock.serverUrl)/UserImage?userId=user-1&tag=photo-tag")
        #expect(mock.api().userImageURL(userId: "user-2", tag: nil) == nil)
    }

    @Test func identifiesTheDeviceOnEveryRequest() async throws {
        mock.on("GET", "/Users/Public", json: [[String: Any]]())

        _ = try await mock.api(accessToken: "token").publicUsers()

        let header = try #require(mock.requests.first?.headers["Authorization"])

        #expect(header.hasPrefix("MediaBrowser Client=\"Meercast\", Device=\"Meercast\", DeviceId=\"device-id\""))
        #expect(header.contains("Token=\"token\""))
    }

    @Test func describesTheDeviceInTheAuthorizationHeader() async throws {
        mock.on("GET", "/Users/Public", json: [[String: Any]]())

        let api = try JellyfinAPI(
            serverUrl: mock.serverUrl, deviceId: "device-id", deviceName: "Meercast on Apple TV", accessToken: "token", urlSession: MockJellyfin.urlSession)

        _ = try await api.publicUsers()

        let header = try #require(mock.requests.first?.headers["Authorization"])

        #expect(header.contains("Client=\"Meercast\", Device=\"Meercast%20on%20Apple%20TV\""))
    }

    @Test func startsQuickConnectOnlyWhenEnabled() async throws {
        mock.on("GET", "/QuickConnect/Enabled", json: true)
        mock.on("POST", "/QuickConnect/Initiate", json: ["Code": "123456", "Secret": "secret"])

        #expect(try await mock.api().startQuickConnect() == QuickConnectSession(code: "123456", secret: "secret"))

        mock.on("GET", "/QuickConnect/Enabled", json: false)

        await #expect(throws: MeercastError("Quick Connect is not enabled on this server.")) {
            try await mock.api().startQuickConnect()
        }
    }

    @Test func pollsAndAuthenticatesWithTheSecret() async throws {
        mock.on("GET", "/QuickConnect/Connect", json: ["Authenticated": true])
        mock.on("POST", "/Users/AuthenticateWithQuickConnect", json: ["AccessToken": "token", "User": ["Id": "user-1", "Name": "Robin"]])

        #expect(try await mock.api().isQuickConnectAuthorized(secret: "secret"))
        #expect(mock.requests("GET", "/QuickConnect/Connect").first?.value("secret") == "secret")

        let result = try await mock.api().authenticateQuickConnect(secret: "secret")

        #expect(result.accessToken == "token")
        #expect(result.user == PublicUser(id: "user-1", name: "Robin"))
        #expect(mock.requests("POST", "/Users/AuthenticateWithQuickConnect").first?.json["Secret"] as? String == "secret")
    }

    @Test func revokesAccessTokensServerSideBestEffort() async {
        mock.on("POST", "/Sessions/Logout") { _ in .noContent }

        await mock.api().revokeAccessToken("discarded-token")
        await mock.api().revokeAccessToken(nil)

        let logouts = mock.requests("POST", "/Sessions/Logout")

        #expect(logouts.count == 1)
        #expect(logouts.first?.headers["Authorization"]?.contains("Token=\"discarded-token\"") == true)

        mock.on("POST", "/Sessions/Logout") { _ in MockJellyfin.Response(status: 500) }
        await mock.api().revokeAccessToken("another-token")
    }
}

@Suite struct StartupMediaTests {
    let mock = MockJellyfin()

    @Test func usesTheFirstPartiallyWatchedTaggedResumeItem() async throws {
        mock.on(
            "GET", "/UserItems/Resume",
            json: items([
                item("not-started", ticks: 0),
                item("resume-1", series: "series-1", seriesName: "Show", ticks: 300_000_000, runTimeTicks: 13_200_000_000),
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "resume-1")
        #expect(current.resumePositionSeconds == 30)
        #expect(current.runtimeLabel == "22 min")
        #expect(current.seriesName == "Show")

        let request = try #require(mock.requests("GET", "/UserItems/Resume").first)

        #expect(request.values("fields").contains("Tags"))
        #expect(request.value("enableUserData") == "true")
        #expect(request.value("userId") == "user-1")
        #expect(request.value("limit") == "100")
        // The resume-hit path stays minimal: no queue page prefetch.
        #expect(mock.requests("GET", "/Items").isEmpty)
    }

    @Test func ignoresPlayedResumeItemsWithResidualTicks() async throws {
        mock.on(
            "GET", "/UserItems/Resume",
            json: items([
                item("played-residual", ticks: 500, played: true),
                item("actually-resumable", ticks: 100),
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "actually-resumable")
    }

    @Test func qualifiesAnUntaggedResumeEpisodeThroughItsTaggedSeries() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([item("episode", series: "tagged-series", tags: [], ticks: 10)]))
        routeItems(mock, taggedSeries: ["tagged-series"])

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "episode")

        let seriesCheck = try #require(mock.requests("GET", "/Items").first)

        #expect(seriesCheck.values("ids") == ["tagged-series"])
        #expect(seriesCheck.values("includeItemTypes") == ["Series"])
        #expect(seriesCheck.values("tags") == ["meercast"])
        #expect(seriesCheck.values("fields").contains("Tags"))
    }

    @Test func fallsBackToRankingWhenTheResumeSeriesIsNotTagged() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([item("untagged", series: "other-series", tags: [], ticks: 10)]))
        routeItems(mock, queue: [item("movie-1", type: "Movie")])

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "movie-1")

        let queuePage = try #require(mock.requests("GET", "/Items").last)

        #expect(queuePage.values("includeItemTypes") == ["Series", "Movie", "Video", "MusicVideo", "Trailer"])
        #expect(queuePage.values("mediaTypes").isEmpty)
        #expect(queuePage.values("sortBy") == ["Random"])
        #expect(queuePage.values("fields").contains("Overview"))
        #expect(queuePage.values("enableImageTypes").contains("Logo"))
        #expect(queuePage.value("limit") == "100")
        #expect(queuePage.value("recursive") == "true")
        #expect(queuePage.values("tags") == ["meercast"])
        #expect(queuePage.values("fields").contains("Tags"))
        #expect(queuePage.value("enableUserData") == "true")
    }

    @Test func resolvesATaggedSeriesUnitToItsNextEpisodeAndSkipsEmptySeries() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(
            mock,
            queue: [
                item("empty-show", type: "Series"),
                item("active-show", type: "Series"),
            ]
        )
        mock.on("GET", "/Shows/empty-show/Episodes", json: items([]))
        mock.on(
            "GET", "/Shows/active-show/Episodes",
            json: items([
                item("e1", series: "active-show", season: 1, episode: 1, played: true),
                item("e2", series: "active-show", season: 1, episode: 2),
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "e2")
        #expect(current.seriesId == "active-show")
    }

    @Test func fallsBackToDirectlyTaggedEpisodesWhenNoTopLevelUnitIsTagged() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        mock.on("GET", "/Items") { request in
            if request.values("includeItemTypes") == ["Episode"] {
                return .json(items([item("solo-ep", series: "untagged-show", season: 1, episode: 1)]))
            }

            return .json(items([]))
        }
        mock.on("GET", "/Shows/untagged-show/Episodes", json: items([item("solo-ep", series: "untagged-show", season: 1, episode: 1)]))

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "solo-ep")
    }

    @Test func acceptsAValidLastActiveHintEvenWhenTheQueuePrefetchFails() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock, queueStatus: 500, lookup: [item("last-active", ticks: 50)])

        let current = try await mock.client().startupMedia(lastActiveItemId: "last-active", recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "last-active")
    }

    @Test func ignoresAStaleLastActiveHint() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock, queue: [item("ranked", type: "Movie")], lookup: [item("finished", ticks: 0)])

        let current = try await mock.client().startupMedia(lastActiveItemId: "finished", recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "ranked")
    }

    @Test func demotesRecentlyCompletedItemsInTheRankedFallback() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock, queue: [item("just-watched", type: "Movie"), item("fresh", type: "Movie")])

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: ["just-watched"], recentSeriesIds: [])

        #expect(current.itemId == "fresh")
    }

    @Test func failsWhenNoTaggedVideoExists() async {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock)

        await #expect(throws: NoTaggedMediaError()) {
            try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])
        }
    }

    @Test func resolvesARankedSeriesCandidateToTheFirstUnplayedEpisodeAfterProgress() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock, queue: [item("e1", series: "show", season: 1, episode: 1)])
        mock.on(
            "GET", "/Shows/show/Episodes",
            json: items([
                item("e1", series: "show", season: 1, episode: 1, played: true),
                // Started then abandoned: Jellyfin bumped LastPlayedDate, but
                // there is no position and it is not played.
                item("e2", series: "show", season: 1, episode: 2, lastPlayed: "2026-01-01T00:00:00.0000000Z"),
                item("e3", series: "show", season: 1, episode: 3, played: true),
                item("e4", series: "show", season: 1, episode: 4),
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "e4")

        let episodes = try #require(mock.requests("GET", "/Shows/show/Episodes").first)

        #expect(episodes.value("enableUserData") == "true")
        #expect(episodes.values("fields").contains("Overview"))
        #expect(episodes.values("enableImageTypes").contains("Logo"))
        #expect(episodes.values("fields").contains("Tags"))
        #expect(episodes.value("userId") == "user-1")
    }

    @Test func prefersAPartiallyWatchedEpisodeOfTheRankedSeries() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([]))
        routeItems(mock, queue: [item("e1", series: "show", season: 1, episode: 1)])
        mock.on(
            "GET", "/Shows/show/Episodes",
            json: items([
                item("e1", series: "show", season: 1, episode: 1, played: true),
                item("e2", series: "show", season: 1, episode: 2, ticks: 180_000_000),
                item("e3", series: "show", season: 1, episode: 3),
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.itemId == "e2")
        #expect(current.resumePositionSeconds == 18)
    }
}

@Suite struct RankedNextMediaTests {
    let mock = MockJellyfin()

    @Test func excludesTheCurrentItemAndRequestedItemsAndSeries() async throws {
        routeItems(
            mock,
            queue: [
                item("current", type: "Movie"),
                item("skipped", type: "Movie"),
                item("skipped-series-episode", series: "skipped-series"),
                item("eligible", type: "Movie"),
            ]
        )

        let next = try await mock.client().rankedNextMedia(
            after: media("current"),
            context: PlaybackQueueContext(excludeItemIds: ["skipped"], excludeSeriesIds: ["skipped-series"])
        )

        #expect(next?.itemId == "eligible")
    }

    @Test func neverResolvesToTheCurrentlyPlayingEpisode() async throws {
        routeItems(mock, queue: [item("show", type: "Series")])
        mock.on(
            "GET", "/Shows/show/Episodes",
            json: items([
                item("e1", series: "show", season: 1, episode: 1),
                item("current", series: "show", season: 1, episode: 2, ticks: 50),
                item("e3", series: "show", season: 1, episode: 3),
            ])
        )

        let next = try await mock.client().rankedNextMedia(after: media("current", seriesId: "show"), context: PlaybackQueueContext())

        #expect(next?.itemId == "e3")
    }

    @Test func skipsASeriesWhoseRemainingEpisodesAreAllExcluded() async throws {
        routeItems(mock, queue: [item("left", series: "exhausted"), item("movie", type: "Movie")])
        mock.on("GET", "/Shows/exhausted/Episodes", json: items([item("left", series: "exhausted"), item("only-left", series: "exhausted")]))

        let next = try await mock.client().rankedNextMedia(
            after: media("current"),
            context: PlaybackQueueContext(excludeItemIds: ["only-left", "left"])
        )

        #expect(next?.itemId == "movie")
    }

    @Test func returnsNilWhenExclusionsExhaustThePool() async throws {
        routeItems(mock, queue: [item("current", type: "Movie")])

        #expect(try await mock.client().rankedNextMedia(after: media("current"), context: PlaybackQueueContext()) == nil)
    }

    @Test func cachesSeriesEpisodePagesUntilPlaybackChangesWatchState() async throws {
        routeItems(mock, queue: [item("e1", series: "show", season: 1, episode: 1)])
        mock.on("GET", "/Shows/show/Episodes", json: items([item("e1", series: "show", season: 1, episode: 1)]))
        mock.on("POST", "/Items/e1/PlaybackInfo", json: playbackInfo())
        mock.on("POST", "/Sessions/Playing/Stopped") { _ in .noContent }

        let client = mock.client()

        _ = try await client.rankedNextMedia(after: media("other"), context: PlaybackQueueContext())
        _ = try await client.rankedNextMedia(after: media("other"), context: PlaybackQueueContext())
        #expect(mock.requests("GET", "/Shows/show/Episodes").count == 1)

        let source = try await client.playbackSource(for: media("e1", seriesId: "show"))

        try await client.reportPlaybackStopped(source, positionSeconds: 10)
        _ = try await client.rankedNextMedia(after: media("other"), context: PlaybackQueueContext())
        #expect(mock.requests("GET", "/Shows/show/Episodes").count == 2)
    }
}

@Suite struct PlaybackSourceTests {
    let mock = MockJellyfin()

    @Test func prefersDirectPlayWithHeaderAuthorization() async throws {
        mock.on(
            "POST", "/Items/item-1/PlaybackInfo",
            json: [
                "MediaSources": [
                    [
                        "Container": "mp4", "Id": "media-source-1", "RequiredHttpHeaders": ["X-Media-Source": "direct"],
                        "SupportsDirectPlay": true, "SupportsDirectStream": true, "TranscodingUrl": "/videos/item-1/master.m3u8",
                    ]
                ],
                "PlaySessionId": "play-session-1",
            ]
        )

        let source = try await mock.client().playbackSource(for: media())
        let url = try #require(URLComponents(url: source.url, resolvingAgainstBaseURL: false))
        let query = Dictionary(uniqueKeysWithValues: (url.queryItems ?? []).map { ($0.name, $0.value) })

        #expect(source.playMethod == .directPlay)
        #expect(source.mediaSourceId == "media-source-1")
        #expect(source.playSessionId == "play-session-1")
        #expect(url.path == "/Videos/item-1/stream.mp4")
        #expect(query["static"] == "true")
        #expect(query["mediaSourceId"] == "media-source-1")
        #expect(query["playSessionId"] == "play-session-1")
        #expect(query["deviceId"] == "device-id")
        #expect(!source.url.absoluteString.contains("access-token"))
        #expect(source.headers["Authorization"]?.contains("Token=\"access-token\"") == true)
        #expect(source.headers["X-Media-Source"] == "direct")

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)
        let profile = try #require(request.json["DeviceProfile"] as? [String: Any])

        #expect(request.json["UserId"] as? String == "user-1")
        #expect(request.json["EnableDirectPlay"] as? Bool == true)
        #expect(request.value("userId") == "user-1")
        #expect(profile["Name"] as? String == "Meercast AVPlayer")
        #expect((profile["TranscodingProfiles"] as? [[String: Any]])?.first?["Protocol"] as? String == "hls")
    }

    @Test func usesDirectStreamWhenDirectPlayIsUnavailable() async throws {
        mock.on(
            "POST", "/Items/item-1/PlaybackInfo",
            json: ["MediaSources": [["Container": "mkv", "Id": "ms", "SupportsDirectPlay": true, "SupportsDirectStream": true]], "PlaySessionId": "ps"]
        )

        let source = try await mock.client().playbackSource(for: media())

        #expect(source.playMethod == .directStream)
        #expect(source.url.path() == "/Videos/item-1/stream.mp4")
        #expect(source.url.query()?.contains("enableAutoStreamCopy=true") == true)
        #expect(source.headers["Authorization"] != nil)
    }

    @Test func fallsBackToTranscodingResolvedAgainstTheServerBasePath() async throws {
        mock.on("POST", "/stable/Items/item-1/PlaybackInfo", json: playbackInfo())

        let api = try JellyfinAPI(serverUrl: mock.serverUrl + "/stable", deviceId: "device-id", accessToken: "token", urlSession: MockJellyfin.urlSession)
        let source = try await JellyfinClient(api: api, userId: "user-1").playbackSource(for: media())

        #expect(source.playMethod == .transcode)
        #expect(source.url.absoluteString == "\(mock.serverUrl)/stable/videos/item-1/master.m3u8?ApiKey=server-key")
        #expect(source.headers.isEmpty)
    }

    @Test func mapsAudioAndSubtitleTrackMetadata() async throws {
        mock.on(
            "POST", "/Items/item-1/PlaybackInfo",
            json: [
                "MediaSources": [
                    [
                        "Id": "ms", "TranscodingUrl": "/master.m3u8",
                        "MediaStreams": [
                            ["Index": 0, "Type": "Video"],
                            ["Index": 1, "Type": "Audio", "DisplayTitle": "English", "IsDefault": true, "Language": "eng"],
                            ["Index": 2, "Type": "Subtitle", "DeliveryMethod": "External", "IsExternal": true, "IsForced": true, "Language": "nld"],
                            ["Type": "Audio"],
                        ],
                    ]
                ]
            ]
        )

        let source = try await mock.client().playbackSource(for: media())

        #expect(source.audioTracks == [PlaybackTrack(displayTitle: "English", index: 1, isDefault: true, language: "eng")])
        #expect(
            source.subtitleTracks == [
                PlaybackTrack(displayTitle: nil, index: 2, isDefault: false, language: "nld", deliveryMethod: "External", isExternal: true, isForced: true)
            ]
        )
    }

    @Test func offersRemuxableFMP4BeforeTheCompatibleTSFallback() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        _ = try await mock.client().playbackSource(for: media())

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)
        let profile = try #require(request.json["DeviceProfile"] as? [String: Any])
        let transcoding = try #require(profile["TranscodingProfiles"] as? [[String: Any]])
        let subtitles = try #require(profile["SubtitleProfiles"] as? [[String: Any]])

        #expect(transcoding.map { $0["Container"] as? String } == ["mp4", "ts"])
        // H.264 first: it is what Jellyfin encodes to when it cannot remux.
        #expect(transcoding[0]["VideoCodec"] as? String == "h264,hevc")
        #expect(transcoding[1]["VideoCodec"] as? String == "h264")
        #expect(transcoding.allSatisfy { $0["Protocol"] as? String == "hls" && $0["EnableSubtitlesInManifest"] as? Bool == true })
        #expect(subtitles.first?["Method"] as? String == "Hls")
    }

    /// `AVPlayer` reports no failure for these: the clock runs over a black
    /// picture or an audio-only screen, so the server must avoid them.
    @Test func rulesOutVideoThePlayerCannotShowButDoesNotReport() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        _ = try await mock.client().playbackSource(for: media())

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)
        let profile = try #require(request.json["DeviceProfile"] as? [String: Any])
        let codecProfiles = try #require(profile["CodecProfiles"] as? [[String: Any]])
        let condition = { (codec: String) -> [String: Any]? in
            let codecProfile = codecProfiles.first { $0["Codec"] as? String == codec }

            return (codecProfile?["Conditions"] as? [[String: Any]])?.first
        }

        #expect(codecProfiles.allSatisfy { $0["Type"] as? String == "Video" })
        #expect(condition("h264")?["Property"] as? String == "VideoBitDepth")
        #expect(condition("h264")?["Condition"] as? String == "LessThanEqual")
        #expect(condition("h264")?["Value"] as? String == "8")
        #expect(condition("h264")?["IsRequired"] as? Bool == true)
        #expect(condition("hevc")?["Property"] as? String == "VideoCodecTag")
        #expect(condition("hevc")?["Value"] as? String == "hvc1|dvh1")
    }

    @Test func doesNotAdvertiseHEVCToDevicesThatCannotDecodeIt() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        _ = try await mock.client(decodesHEVC: false).playbackSource(for: media())

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)
        let profile = try #require(request.json["DeviceProfile"] as? [String: Any])
        let codecs = ((profile["DirectPlayProfiles"] as? [[String: Any]]) ?? []) + ((profile["TranscodingProfiles"] as? [[String: Any]]) ?? [])

        #expect(!codecs.isEmpty)
        #expect(codecs.allSatisfy { $0["VideoCodec"] as? String == "h264" })
    }

    @Test func capsTheBitrateAtTheMeasuredConnectionAndMeasuresOnce() async throws {
        let clock = Mutex(ContinuousClock.now)

        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        // Advance the injected clock by 1 s per download (~4 Mbit/s for 500 KB).
        mock.on("GET", "/Playback/BitrateTest") { request in
            clock.withLock { $0 += .seconds(1) }
            return MockJellyfin.Response(body: Data(count: Int(request.value("size") ?? "") ?? 0))
        }

        let client = JellyfinClient(
            api: mock.api(accessToken: "access-token"),
            userId: "user-1",
            decodesHEVC: true,
            monotonicNow: { clock.withLock { $0 } }
        )

        _ = try await client.playbackSource(for: media())
        _ = try await client.playbackSource(for: media())

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)
        let bitrate = try #require(request.json["MaxStreamingBitrate"] as? Int)
        let profile = try #require(request.json["DeviceProfile"] as? [String: Any])

        #expect((1_000_000..<5_000_000).contains(bitrate))
        #expect(request.value("maxStreamingBitrate") == String(bitrate))
        #expect(profile["MaxStreamingBitrate"] as? Int == bitrate)
        #expect(mock.requests("GET", "/Playback/BitrateTest").count == 1)
    }

    @Test func fallsBackToTheDeviceLimitWithoutABitrateMeasurement() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        mock.on("GET", "/Playback/BitrateTest") { _ in MockJellyfin.Response(status: 500) }

        _ = try await mock.client().playbackSource(for: media())

        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)

        #expect(request.json["MaxStreamingBitrate"] as? Int == 120_000_000)
    }

    @Test func detectsLocalNetworkHostsAndSkipsBitrateProbing() async throws {
        for local in [
            "localhost", "127.0.0.1", "10.0.0.5", "172.16.0.1", "172.31.255.254", "192.168.1.10", "169.254.1.2", "jellyfin.local", "nas", "::1", "fe80::1",
            "fd00::1",
        ] {
            #expect(isLocalNetworkHost(local))
        }

        for remote in ["demo.jellyfin.org", "jellyfin.example.test", "172.32.0.1", "8.8.8.8", nil, ""] {
            #expect(!isLocalNetworkHost(remote))
        }

        let localMock = MockJellyfin(host: "jellyfin-\(UUID().uuidString.lowercased()).local")

        localMock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        localMock.on("GET", "/Playback/BitrateTest") { _ in MockJellyfin.Response(body: Data(count: 100)) }

        _ = try await localMock.client().playbackSource(for: media())

        let request = try #require(localMock.requests("POST", "/Items/item-1/PlaybackInfo").first)

        #expect(request.json["MaxStreamingBitrate"] as? Int == 120_000_000)
        #expect(localMock.requests("GET", "/Playback/BitrateTest").isEmpty)
    }

    @Test func boundsHowLongAnApiRequestMayWait() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())
        _ = try await mock.client().playbackSource(for: media())

        #expect(mock.requests("POST", "/Items/item-1/PlaybackInfo").first?.timeoutInterval == 15)
    }

    /// A direct-playable file with two audio tracks and two subtitles (text + image).
    private func routeTrackNegotiation(defaultAudio: Int = 1, defaultSubtitle: Int? = nil, hlsStatus: Int = 200) {
        mock.on("POST", "/Items/item-1/PlaybackInfo") { request in
            let streams: [[String: Any]] = [
                ["Index": 0, "Type": "Video"],
                ["Index": 1, "Type": "Audio", "DisplayTitle": "English", "IsDefault": true],
                ["Index": 2, "Type": "Audio", "DisplayTitle": "Japanese"],
                ["Index": 3, "Type": "Subtitle", "DisplayTitle": "Dutch", "IsTextSubtitleStream": true],
                ["Index": 4, "Type": "Subtitle", "DisplayTitle": "PGS", "IsTextSubtitleStream": false],
            ]

            if request.json["EnableDirectPlay"] as? Bool == false {
                return .json(
                    [
                        "MediaSources": [["Id": "ms", "TranscodingUrl": "/master.m3u8", "MediaStreams": streams]],
                        "PlaySessionId": "hls",
                    ],
                    status: hlsStatus
                )
            }

            var source: [String: Any] = [
                "Id": "ms", "Container": "mp4", "SupportsDirectPlay": true, "MediaStreams": streams, "DefaultAudioStreamIndex": defaultAudio,
            ]

            source["DefaultSubtitleStreamIndex"] = defaultSubtitle

            return .json(["MediaSources": [source], "PlaySessionId": "direct"])
        }
    }

    @Test func keepsDirectPlayWhenJellyfinPrefersTheFilesDefaultTracks() async throws {
        routeTrackNegotiation(defaultAudio: 1, defaultSubtitle: -1)

        let source = try await mock.client().playbackSource(for: media())

        #expect(source.playMethod == .directPlay)
        #expect(source.selectedAudioIndex == 1)
        #expect(source.selectedSubtitleIndex == nil)
        #expect(mock.requests("POST", "/Items/item-1/PlaybackInfo").count == 1)
    }

    @Test func streamsThePreferredAudioThatDirectPlayCannotSelect() async throws {
        routeTrackNegotiation(defaultAudio: 2)

        let source = try await mock.client().playbackSource(for: media())
        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").last)

        #expect(source.playMethod == .transcode)
        #expect(source.selectedAudioIndex == 2)
        #expect(request.json["AudioStreamIndex"] as? Int == 2)
        // Jellyfin rejects stream indexes without their media source.
        #expect(request.json["MediaSourceId"] as? String == "ms")
        #expect(request.json["EnableDirectStream"] as? Bool == false)
    }

    @Test func streamsThePreferredSubtitleThatDirectPlayCannotShow() async throws {
        routeTrackNegotiation(defaultSubtitle: 3)

        let source = try await mock.client().playbackSource(for: media())

        #expect(source.playMethod == .transcode)
        #expect(source.selectedSubtitle?.displayTitle == "Dutch")
    }

    private func transcodingContainers(_ request: MockJellyfin.Request?) -> [String?] {
        let profile = request?.json["DeviceProfile"] as? [String: Any]

        return (profile?["TranscodingProfiles"] as? [[String: Any]] ?? []).map { $0["Container"] as? String }
    }

    @Test func usesTSSegmentsForTextSubtitlesSoTheyLineUpWithTheVideo() async throws {
        routeTrackNegotiation(defaultSubtitle: 3)

        _ = try await mock.client().playbackSource(for: media())

        #expect(transcodingContainers(mock.requests("POST", "/Items/item-1/PlaybackInfo").last) == ["ts"])
    }

    @Test func usesTSSegmentsWhenChoosingATextSubtitleOnAnHlsSource() async throws {
        routeTrackNegotiation()

        var options = PlaybackOptions()

        options.allowsDirect = false
        options.selectTracks(mediaSourceId: "ms", audio: nil, subtitle: 3)

        _ = try await mock.client().playbackSource(for: media(), options: options)

        let requests = mock.requests("POST", "/Items/item-1/PlaybackInfo")

        #expect(requests.count == 2)
        #expect(transcodingContainers(requests.last) == ["ts"])
        #expect(requests.last?.json["SubtitleStreamIndex"] as? Int == 3)
    }

    @Test func keepsFMP4ForBurnedInImageSubtitles() async throws {
        routeTrackNegotiation()

        var options = PlaybackOptions()

        options.allowsDirect = false
        options.selectTracks(mediaSourceId: "ms", audio: nil, subtitle: 4)

        _ = try await mock.client().playbackSource(for: media(), options: options)

        let requests = mock.requests("POST", "/Items/item-1/PlaybackInfo")

        #expect(requests.count == 1)
        #expect(transcodingContainers(requests.last) == ["mp4", "ts"])
    }

    @Test func keepsTheDirectSourceWhenItsTracksCannotBeStreamed() async throws {
        routeTrackNegotiation(defaultAudio: 2, hlsStatus: 500)

        let source = try await mock.client().playbackSource(for: media())

        #expect(source.playMethod == .directPlay)
    }

    @Test func sendsExplicitOptionsInTheQueryAndBody() async throws {
        routeTrackNegotiation()

        var options = PlaybackOptions()

        options.allowsDirect = false
        options.allowsVideoCopy = false
        options.selectTracks(mediaSourceId: "ms", audio: 2, subtitle: nil)

        let source = try await mock.client().playbackSource(for: media(), options: options)
        let request = try #require(mock.requests("POST", "/Items/item-1/PlaybackInfo").first)

        #expect(source.selectedSubtitleIndex == nil)
        #expect(source.selectedAudioIndex == 2)
        #expect(request.value("allowVideoStreamCopy") == "false")
        #expect(request.value("audioStreamIndex") == "2")
        #expect(request.value("subtitleStreamIndex") == "-1")
        #expect(request.value("mediaSourceId") == "ms")
        #expect(request.json["AllowVideoStreamCopy"] as? Bool == false)
        #expect(request.json["SubtitleStreamIndex"] as? Int == -1)
    }

    @Test func reportsTheTracksInUseSoJellyfinCanRememberThem() async throws {
        routeTrackNegotiation(defaultAudio: 2, defaultSubtitle: 3)

        for path in ["/Sessions/Playing", "/Sessions/Playing/Progress"] {
            mock.on("POST", path) { _ in .noContent }
        }

        let client = mock.client()
        let source = try await client.playbackSource(for: media())

        try await client.reportPlaybackStarted(source, positionSeconds: 0)
        try await client.reportPlaybackProgress(source, positionSeconds: 1, isPaused: false)

        for path in ["/Sessions/Playing", "/Sessions/Playing/Progress"] {
            let report = try #require(mock.requests("POST", path).first)

            #expect(report.json["AudioStreamIndex"] as? Int == 2)
            #expect(report.json["SubtitleStreamIndex"] as? Int == 3)
        }
    }

    @Test func rejectsPlaybackWithoutAPlayableSource() async {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: ["MediaSources": [["Id": "ms"]]])

        await #expect(throws: MeercastError("Unable to start playback.")) {
            try await mock.client().playbackSource(for: media())
        }
    }

    @Test func reportsPlaystateWithTicksAndPlayMethod() async throws {
        mock.on("POST", "/Items/item-1/PlaybackInfo", json: playbackInfo())

        for path in ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"] {
            mock.on("POST", path) { _ in .noContent }
        }

        let client = mock.client()
        let source = try await client.playbackSource(for: media())

        try await client.reportPlaybackStarted(source, positionSeconds: 1.5)
        try await client.reportPlaybackProgress(source, positionSeconds: 12, isPaused: true)
        try await client.reportPlaybackStopped(source, positionSeconds: 20)

        let start = try #require(mock.requests("POST", "/Sessions/Playing").first?.json)
        let progress = try #require(mock.requests("POST", "/Sessions/Playing/Progress").first?.json)
        let stop = try #require(mock.requests("POST", "/Sessions/Playing/Stopped").first?.json)

        #expect(start["ItemId"] as? String == "item-1")
        #expect(start["MediaSourceId"] as? String == "media-source-1")
        #expect(start["PlaySessionId"] as? String == "play-session-1")
        #expect(start["PositionTicks"] as? Int == 15_000_000)
        #expect(start["PlayMethod"] as? String == "Transcode")
        #expect(start["CanSeek"] as? Bool == true)
        #expect(progress["IsPaused"] as? Bool == true)
        #expect(progress["PositionTicks"] as? Int == 120_000_000)
        #expect(stop["Failed"] as? Bool == false)
        #expect(stop["PositionTicks"] as? Int == 200_000_000)
    }
}

@Suite struct PreviewImageTests {
    let mock = MockJellyfin()

    @Test func requestsResizedThumbnailsAndShowBackdrops() async throws {
        mock.on(
            "GET", "/UserItems/Resume",
            json: items([
                item(
                    "episode", series: "show", ticks: 1,
                    extra: [
                        "ImageTags": ["Primary": "primary-tag"],
                        "BackdropImageTags": ["episode-still"],
                        "ParentBackdropItemId": "show",
                        "ParentBackdropImageTags": ["show-backdrop"],
                    ]
                )
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.thumbnailURL?.absoluteString == "\(mock.serverUrl)/Items/episode/Images/Primary?maxWidth=1280&quality=80&tag=primary-tag")
        // Episodes never use their own still as the show backdrop.
        #expect(current.backdropURL?.absoluteString == "\(mock.serverUrl)/Items/show/Images/Backdrop?maxWidth=1920&quality=80&tag=show-backdrop")
    }

    @Test func usesAMoviesOwnBackdropAndAllowsMissingImages() async throws {
        mock.on("GET", "/UserItems/Resume", json: items([item("movie", type: "Movie", ticks: 1, extra: ["BackdropImageTags": ["movie-backdrop"]])]))

        let movie = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(movie.backdropURL?.absoluteString == "\(mock.serverUrl)/Items/movie/Images/Backdrop?maxWidth=1920&quality=80&tag=movie-backdrop")

        mock.on("GET", "/UserItems/Resume", json: items([item("plain", type: "Video", ticks: 1)]))

        let plain = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        // Without image tags there is nothing to fetch, so no URL is built.
        #expect(plain.backdropURL == nil)
        #expect(plain.thumbnailURL == nil)
    }

    @Test func picksWidescreenArtworkForTiles() throws {
        let still = try #require(URL(string: "https://jellyfin.example.test/still"))
        let backdrop = try #require(URL(string: "https://jellyfin.example.test/backdrop"))

        // An episode's still shows the episode; a movie's primary image is a poster.
        #expect(CurrentMedia(itemId: "e", backdropURL: backdrop, seriesId: "s", thumbnailURL: still, title: "E").landscapeArtworkURL == still)
        #expect(CurrentMedia(itemId: "e", backdropURL: backdrop, seriesId: "s", title: "E").landscapeArtworkURL == backdrop)
        #expect(CurrentMedia(itemId: "m", backdropURL: backdrop, thumbnailURL: still, title: "M").landscapeArtworkURL == backdrop)
        #expect(CurrentMedia(itemId: "m", thumbnailURL: still, title: "M").landscapeArtworkURL == still)
    }
}

@Suite struct PreviewMetadataTests {
    let mock = MockJellyfin()

    @Test func mapsEpisodeMetadataAndTheInheritedSeriesLogo() async throws {
        mock.on(
            "GET", "/UserItems/Resume",
            json: items([
                item(
                    "episode", series: "show", seriesName: "Mad Men", season: 1, episode: 2, ticks: 600_000_000, runTimeTicks: 28_800_000_000,
                    extra: [
                        "Overview": "  Don continues to conceal his past.\n",
                        "ProductionYear": 2007,
                        "OfficialRating": "TV-14",
                        "CommunityRating": 8.1,
                        "ParentLogoItemId": "show",
                        "ParentLogoImageTag": "show-logo",
                    ]
                )
            ])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.overview == "Don continues to conceal his past.")
        #expect(current.productionYear == 2007)
        #expect(current.officialRating == "TV-14")
        #expect(current.communityRating == 8.1)
        #expect(current.seasonNumber == 1)
        #expect(current.episodeNumber == 2)
        #expect(current.runtimeSeconds == 2_880)
        #expect(current.logoURL?.absoluteString == "\(mock.serverUrl)/Items/show/Images/Logo?maxWidth=1000&quality=90&tag=show-logo")
    }

    @Test func usesAMoviesOwnLogoAndNoEpisodeNumbers() async throws {
        mock.on(
            "GET", "/UserItems/Resume",
            json: items([item("movie", type: "Movie", episode: 3, ticks: 1, extra: ["ImageTags": ["Logo": "movie-logo"], "Overview": "   "])])
        )

        let current = try await mock.client().startupMedia(lastActiveItemId: nil, recentItemIds: [], recentSeriesIds: [])

        #expect(current.logoURL?.absoluteString == "\(mock.serverUrl)/Items/movie/Images/Logo?maxWidth=1000&quality=90&tag=movie-logo")
        #expect(current.episodeNumber == nil)
        #expect(current.episodeLabel == nil)
        #expect(current.overview == nil)
    }
}

@Suite struct CurrentMediaTests {
    @Test func labelsEpisodesAndRuntime() {
        #expect(CurrentMedia(itemId: "e", title: "E").episodeLabel == nil)
        #expect(CurrentMedia(itemId: "e", seasonNumber: 1, title: "E").episodeLabel == "S1")
        #expect(CurrentMedia(itemId: "e", episodeNumber: 2, seasonNumber: 1, title: "E").episodeLabel == "S1 · E2")
        #expect(CurrentMedia(itemId: "e", episodeNumber: 2, title: "E").episodeLabel == "E2")
        #expect(CurrentMedia(itemId: "e", runtimeSeconds: 2_880, title: "E").runtimeLabel == "48 min")
        #expect(CurrentMedia(itemId: "e", runtimeSeconds: 20, title: "E").runtimeLabel == nil)
    }

    @Test func reportsResumeProgressAndTimeLeft() {
        let resumable = CurrentMedia(itemId: "e", resumePositionSeconds: 900, runtimeSeconds: 2_880, title: "E")

        #expect(resumable.progress == 900.0 / 2_880.0)
        #expect(resumable.remainingLabel == "33 min left")
        #expect(CurrentMedia(itemId: "e", resumePositionSeconds: 2_870, runtimeSeconds: 2_880, title: "E").remainingLabel == "1 min left")
        #expect(CurrentMedia(itemId: "e", resumePositionSeconds: 2_880, runtimeSeconds: 2_880, title: "E").remainingLabel == "Almost done")
        #expect(CurrentMedia(itemId: "e", runtimeSeconds: 2_880, title: "E").progress == nil)
        #expect(CurrentMedia(itemId: "e", resumePositionSeconds: 900, title: "E").remainingLabel == nil)
    }

    @Test func titlesEpisodesAndStandaloneItems() {
        let episode = CurrentMedia(itemId: "e", episodeNumber: 2, seasonNumber: 1, seriesName: "Mad Men", title: "Ladies Room")
        let movie = CurrentMedia(itemId: "m", title: "Alien")

        #expect(episode.headline == "Mad Men")
        #expect(episode.episodeLine == "S1 · E2 · Ladies Room")
        #expect(movie.headline == "Alien")
        #expect(movie.episodeLine == nil)
    }
}

@Suite struct MediaSegmentTests {
    let mock = MockJellyfin()

    @Test func requestsSkippableSegmentsAndConvertsTicks() async throws {
        mock.on(
            "GET", "/MediaSegments/item-1",
            json: items([
                ["Type": "Outro", "StartTicks": 25_000_000_000, "EndTicks": 26_000_000_000],
                ["Type": "Intro", "StartTicks": 300_000_000, "EndTicks": 900_000_000],
                ["Type": "Commercial", "StartTicks": 1, "EndTicks": 2],
                ["Type": "Recap", "StartTicks": 5, "EndTicks": 5],
            ])
        )

        let segments = try await mock.client().mediaSegments(itemId: "item-1")

        #expect(
            segments == [
                MediaSegment(kind: .intro, startSeconds: 30, endSeconds: 90),
                MediaSegment(kind: .outro, startSeconds: 2_500, endSeconds: 2_600),
            ]
        )
        #expect(mock.requests("GET", "/MediaSegments/item-1").first?.values("includeSegmentTypes") == ["Intro", "Recap", "Outro"])
    }
}

@Suite struct TrickplayRequestTests {
    let mock = MockJellyfin()

    private func info(width: Int, height: Int = 180, interval: Int = 10_000, count: Int = 250) -> [String: Any] {
        ["Width": width, "Height": height, "TileWidth": 10, "TileHeight": 10, "ThumbnailCount": count, "Interval": interval, "Bandwidth": 1]
    }

    private func routeItem(trickplay: Any?) {
        var extra: [String: Any] = [:]

        extra["Trickplay"] = trickplay
        mock.on("GET", "/Items", json: items([item("item-1", type: "Movie", extra: extra)]))
    }

    @Test func asksTheItemForItsTrickplayAndPicksTheClosestWidth() async throws {
        routeItem(trickplay: [
            "other-source": ["320": info(width: 320)],
            "source-1": ["160": info(width: 160, height: 90), "480": info(width: 480, height: 270), "320": info(width: 320)],
        ])

        let manifest = try #require(await mock.client().trickplayManifest(itemId: "item-1", mediaSourceId: "source-1", preferredWidth: 300))
        let request = try #require(mock.requests("GET", "/Items").first)

        #expect(request.values("fields").contains("Trickplay"))
        #expect(request.values("ids") == ["item-1"])
        #expect(request.value("userId") == "user-1")
        #expect(
            manifest
                == TrickplayManifest(
                    itemId: "item-1", mediaSourceId: "source-1", width: 320, thumbnailWidth: 320, thumbnailHeight: 180,
                    columns: 10, rows: 10, intervalMilliseconds: 10_000, thumbnailCount: 250
                )
        )
        #expect(try await mock.client().trickplayManifest(itemId: "item-1", mediaSourceId: "source-1", preferredWidth: 400)?.width == 480)
        #expect(try await mock.client().trickplayManifest(itemId: "item-1", mediaSourceId: "source-1", preferredWidth: 100)?.width == 160)
    }

    @Test func matchesTheMediaSourceWhateverTheGuidSpelling() async throws {
        routeItem(trickplay: ["0f8fad5bd9cb469fa16570867728950e": ["320": info(width: 320)]])

        let manifest = try await mock.client().trickplayManifest(itemId: "item-1", mediaSourceId: "0F8FAD5B-D9CB-469F-A165-70867728950E")

        #expect(manifest?.width == 320)
        #expect(manifest?.mediaSourceId == "0F8FAD5B-D9CB-469F-A165-70867728950E")
    }

    @Test func hasNoManifestWithoutUsableTrickplay() async throws {
        let client = mock.client()

        for trickplay: Any? in [nil, NSNull(), [:] as [String: Any], ["source-1": NSNull()], ["other-source": ["320": info(width: 320)]]] {
            routeItem(trickplay: trickplay)
            #expect(try await client.trickplayManifest(itemId: "item-1", mediaSourceId: "source-1") == nil)
        }

        routeItem(trickplay: ["source-1": ["320": info(width: 320, interval: 0), "wide": info(width: 640)]])
        #expect(try await client.trickplayManifest(itemId: "item-1", mediaSourceId: "source-1") == nil)

        mock.on("GET", "/Items", json: items([]))
        #expect(try await client.trickplayManifest(itemId: "item-1", mediaSourceId: "source-1") == nil)
    }

    @Test func fetchesASheetWithHeaderAuthorization() async throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])

        mock.on("GET", "/Videos/item-1/Trickplay/320/3.jpg") { _ in MockJellyfin.Response(body: jpeg) }

        let data = try await mock.client().trickplaySheet(TrickplaySheet(itemId: "item-1", mediaSourceId: "source-1", width: 320, index: 3))
        let request = try #require(mock.requests("GET", "/Videos/item-1/Trickplay/320/3.jpg").first)

        #expect(data == jpeg)
        #expect(request.query == ["mediaSourceId": ["source-1"]])
        #expect(request.headers["Authorization"]?.contains("Token=\"access-token\"") == true)
        #expect(request.headers["Accept"] == "image/*")
    }

    @Test func failsForAMissingSheet() async {
        mock.on("GET", "/Videos/item-1/Trickplay/320/9.jpg") { _ in MockJellyfin.Response(status: 404) }

        await #expect(throws: JellyfinHTTPError(status: 404)) {
            try await mock.client().trickplaySheet(TrickplaySheet(itemId: "item-1", mediaSourceId: "source-1", width: 320, index: 9))
        }
    }
}
