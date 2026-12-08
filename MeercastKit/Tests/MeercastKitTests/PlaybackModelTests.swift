import Foundation
import Synchronization
import Testing

@testable import MeercastKit

private func playbackInfo(_ itemId: String) -> MockJellyfin.Response {
    .json([
        "MediaSources": [["Id": "source-\(itemId)", "Container": "mp4", "SupportsDirectPlay": true]],
        "PlaySessionId": "session-\(itemId)",
    ])
}

@MainActor
@Suite struct PreviewModelTests {
    let mock = MockJellyfin()
    let fixture = SessionFixture()

    @Test func loadsStartupMediaWithThePersistedQueueContext() async throws {
        fixture.seed(serverUrl: mock.serverUrl, queues: ["user-1": QueueContext(lastActiveItemId: "hint", recentCompletedItemIds: ["done"])])
        mock.on("GET", "/UserItems/Resume", json: items([]))
        mock.on("GET", "/Items") { request in
            request.values("ids") == ["hint"]
                ? .json(items([item("hint", ticks: 10)]))
                : .json(items([item("done", type: "Movie"), item("fresh", type: "Movie")]))
        }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        #expect(preview.isLoading)
        await preview.loadIfNeeded()

        #expect(session.currentMedia?.itemId == "hint")
        #expect(session.currentMedia?.resumePositionSeconds == 0.000001)
        #expect(!preview.isLoading)
    }

    @Test func measuresTheBitrateOnceTheSuggestionLoadedAndPlaybackReusesIt() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume", json: items([item("movie", type: "Movie", ticks: 1)]))
        mock.on("POST", "/Items/movie/PlaybackInfo") { _ in playbackInfo("movie") }
        // A slow first download ends the measurement after one request.
        mock.on("GET", "/Playback/BitrateTest") { request in
            Thread.sleep(forTimeInterval: 1)
            return MockJellyfin.Response(body: Data(count: Int(request.value("size") ?? "") ?? 0))
        }

        let session = try #require(fixture.sessions().session)

        await PreviewModel(session: session).loadIfNeeded()
        await eventually { mock.requests("GET", "/Playback/BitrateTest").count == 1 }

        _ = try await session.client.playbackSource(for: try #require(session.currentMedia))

        #expect(mock.requests("GET", "/Playback/BitrateTest").count == 1)
        #expect(mock.requests("POST", "/Items/movie/PlaybackInfo").count == 1)
    }

    @Test func showsTheSignInStateWhenPlaybackFoundTheTokenRejected() async throws {
        fixture.seed(serverUrl: mock.serverUrl)

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        session.currentMedia = CurrentMedia(itemId: "a", title: "A")
        preview.playbackRequiresSignIn()

        #expect(session.currentMedia == nil)
        #expect(preview.requiresSignIn)
        #expect(preview.loadError == "The Jellyfin session is no longer valid. Sign in again.")
        #expect(!preview.isLoading)
    }

    @Test func reportsAnEmptyLibraryApartFromOtherFailures() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume", json: items([]))
        mock.on("GET", "/Items", json: items([]))

        let preview = PreviewModel(session: try #require(fixture.sessions().session))

        await preview.loadIfNeeded()

        #expect(preview.isLibraryEmpty)
        #expect(preview.loadError == "No meercast video found.")
        #expect(!preview.requiresSignIn)

        // Tagging something and trying again clears the state.
        mock.on("GET", "/Items", json: items([item("tagged", type: "Movie")]))
        await preview.loadIfNeeded()

        #expect(!preview.isLibraryEmpty)
        #expect(preview.loadError == nil)
        #expect(preview.session.currentMedia?.itemId == "tagged")
    }

    @Test func otherLookupFailuresAreNotAnEmptyLibrary() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 500) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session))

        await preview.loadIfNeeded()

        #expect(!preview.isLibraryEmpty)
        #expect(preview.loadError != nil)
    }

    @Test func keepsExistingPreviewMediaWithoutReloading() async throws {
        fixture.seed(serverUrl: mock.serverUrl)

        let session = try #require(fixture.sessions().session)

        session.currentMedia = CurrentMedia(itemId: "kept", title: "Kept")
        await PreviewModel(session: session).loadIfNeeded()

        #expect(mock.requests.isEmpty)
    }

    @Test func showsLookupFailures() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 401) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session))

        await preview.loadIfNeeded()

        #expect(preview.loadError == "The Jellyfin session is no longer valid. Sign in again.")
        #expect(preview.requiresSignIn)
    }

    @Test func retriesAFailedLookup() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 503) }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        await preview.loadIfNeeded()
        #expect(preview.loadError == "The Jellyfin server returned an error (503).")
        #expect(!preview.requiresSignIn)

        mock.on("GET", "/UserItems/Resume", json: items([item("resume", ticks: 10)]))
        await preview.loadIfNeeded()

        #expect(session.currentMedia?.itemId == "resume")
        #expect(preview.loadError == nil)
    }

    @Test func excludesSkippedItemsAndSeriesFromRepeatedShuffles() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/Items", json: items([item("a", type: "Movie"), item("b", type: "Movie"), item("c", type: "Movie")]))

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        session.currentMedia = CurrentMedia(itemId: "a", title: "A")
        await preview.shuffle()
        #expect(session.currentMedia?.itemId == "b")

        await preview.shuffle()
        #expect(session.currentMedia?.itemId == "c")
        #expect(session.queue == QueueContext())
    }

    @Test func wrapsExclusionsOnceWhenTheLibraryIsExhausted() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/Items", json: items([item("a", type: "Movie"), item("b", type: "Movie")]))

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        session.currentMedia = CurrentMedia(itemId: "a", title: "A")
        await preview.shuffle()
        await preview.shuffle()

        #expect(session.currentMedia?.itemId == "a")
        #expect(preview.loadError == nil)
    }

    private func routeResume(_ id: String) {
        mock.on("GET", "/UserItems/Resume", json: items([item(id, ticks: 10_000_000)]))
    }

    @Test func refreshesAStaleSuggestionWhenReturningToTheForeground() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        routeResume("watched-elsewhere")

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 60)

        session.currentMedia = CurrentMedia(itemId: "old", title: "Old")
        await preview.refreshIfStale(now: Date().addingTimeInterval(61))

        #expect(session.currentMedia?.itemId == "watched-elsewhere")
    }

    @Test func leavesARecentSuggestionAlone() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        routeResume("other")

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 60)

        session.currentMedia = CurrentMedia(itemId: "kept", title: "Kept")
        await preview.refreshIfStale(now: Date().addingTimeInterval(30))

        #expect(session.currentMedia?.itemId == "kept")
        #expect(mock.requests.isEmpty)
    }

    @Test func keepsTheSuggestionWhenARefreshFails() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 503) }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 0)

        session.currentMedia = CurrentMedia(itemId: "kept", title: "Kept")
        await preview.refreshIfStale()

        #expect(session.currentMedia?.itemId == "kept")
        #expect(preview.loadError == nil)
    }

    @Test func asksForSignInWhenARefreshFindsTheTokenRejected() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 401) }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 0)

        session.currentMedia = CurrentMedia(itemId: "kept", title: "Kept")
        await preview.refreshIfStale()

        #expect(session.currentMedia == nil)
        #expect(preview.requiresSignIn)
    }

    @Test func retriesAFailedLookupWhenReturningToTheForeground() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in MockJellyfin.Response(status: 503) }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        await preview.loadIfNeeded()
        #expect(preview.loadError != nil)

        routeResume("back")
        await preview.refreshIfStale()

        #expect(session.currentMedia?.itemId == "back")
        #expect(preview.loadError == nil)
    }

    @Test func refetchesSeriesEpisodesOnRefresh() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume", json: items([]))
        mock.on("GET", "/Items", json: items([item("e1", series: "show")]))
        mock.on("GET", "/Shows/show/Episodes", json: items([item("e1", series: "show", episode: 1)]))

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 0)

        await preview.loadIfNeeded()
        await preview.refreshIfStale()

        #expect(mock.requests("GET", "/Shows/show/Episodes").count == 2)
    }

    @Test func looksAgainAfterAConnectionFailure() async throws {
        fixture.seed(serverUrl: mock.serverUrl)

        let attempts = Mutex(0)

        mock.on("GET", "/UserItems/Resume") { _ in
            attempts.withLock { attempts in
                attempts += 1

                return attempts < 3 ? .failing(.cannotConnectToHost) : .json(items([item("resume", ticks: 10)]))
            }
        }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, connectionRetryDelays: [.milliseconds(1), .milliseconds(1)])

        await preview.loadIfNeeded()

        #expect(session.currentMedia?.itemId == "resume")
        #expect(preview.loadError == nil)
    }

    @Test func givesUpOnConnectionFailuresAfterTheRetries() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in .failing(.cannotConnectToHost) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session), connectionRetryDelays: [.milliseconds(1)])

        await preview.loadIfNeeded()

        #expect(mock.requests("GET", "/UserItems/Resume").count == 2)
        #expect(preview.loadError != nil)
    }

    @Test func doesNotMakeTheUserWaitAgainAfterATimeout() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in .failing(.timedOut) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session), connectionRetryDelays: [.milliseconds(1)])

        await preview.loadIfNeeded()

        #expect(mock.requests("GET", "/UserItems/Resume").count == 1)
        #expect(preview.loadError != nil)
    }

    @Test func keepsCurrentMediaWhenNoOtherVideoExists() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/Items", json: items([item("a", type: "Movie")]))

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        session.currentMedia = CurrentMedia(itemId: "a", title: "A")
        await preview.shuffle()

        #expect(session.currentMedia?.itemId == "a")
        #expect(preview.loadError == "No other meercast video found.")
        #expect(!preview.isShuffling)
    }
}

@MainActor
@Suite struct PlaybackModelTests {
    let mock = MockJellyfin()
    let fixture = SessionFixture()
    /// Owns the active session's queue persistence for the whole test.
    let sessions: SessionModel

    init() {
        fixture.seed(serverUrl: mock.serverUrl)
        sessions = fixture.sessions()

        for path in ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"] {
            mock.on("POST", path) { _ in .noContent }
        }

        mock.on("POST", "/Items/current/PlaybackInfo") { _ in playbackInfo("current") }
        mock.on("POST", "/Items/next/PlaybackInfo") { _ in playbackInfo("next") }
        mock.on("GET", "/Items", json: items([item("current", type: "Movie"), item("next", type: "Movie")]))
        mock.on("GET", "/MediaSegments/current", json: items([]))
        mock.on("GET", "/MediaSegments/next", json: items([]))
    }

    /// Intro 10–40 s and credits from 90 s for the current item.
    private func routeSegments() {
        mock.on(
            "GET", "/MediaSegments/current",
            json: items([
                ["Type": "Outro", "StartTicks": 900_000_000, "EndTicks": 1_000_000_000],
                ["Type": "Intro", "StartTicks": 100_000_000, "EndTicks": 400_000_000],
            ])
        )
    }

    private func start(resumeAt resume: Double = 0) throws -> PlaybackModel {
        let session = try #require(sessions.session)
        let media = CurrentMedia(itemId: "current", resumePositionSeconds: resume, seriesId: "show", title: "Current")

        session.currentMedia = media

        let model = PlaybackModel(session: session, media: media)

        model.start()

        return model
    }

    private func reported(_ path: String) -> [[String: Any]] {
        mock.requests("POST", path).map(\.json)
    }

    @Test func startsTheCurrentMediaAndReportsStartFromItsResumePosition() async throws {
        let model = try start(resumeAt: 42)

        await eventually { model.source != nil && model.nextMedia != nil }
        await eventually { !reported("/Sessions/Playing").isEmpty }

        #expect(model.source?.playMethod == .directPlay)
        #expect(model.nextMedia?.itemId == "next")
        #expect(reported("/Sessions/Playing").first?["PositionTicks"] as? Int == 420_000_000)
        #expect(reported("/Sessions/Playing").first?["PlayMethod"] as? String == "DirectPlay")
    }

    @Test func showsPlaybackSourceFailures() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.state != .loading }

        #expect(model.state == .failed("The Jellyfin server returned an error (500)."))
    }

    @Test func flagsARejectedTokenWhenTheSourceLookupFails() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 401) }

        let model = try start()

        await eventually { model.state != .loading }

        #expect(model.state == .failed("The Jellyfin session is no longer valid. Sign in again."))
        #expect(model.requiresSignIn)

        // Try Again looks again, and a success clears the flag.
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in playbackInfo("current") }
        model.retry()
        await eventually { model.source != nil }

        #expect(!model.requiresSignIn)
    }

    @Test func doesNotFlagOtherSourceFailuresAsSignedOut() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.state != .loading }

        #expect(!model.requiresSignIn)
    }

    /// Direct play until it is ruled out, HLS after, with two audio tracks
    /// and a subtitle, and a fresh play session per request as on a real server.
    private func routeNegotiation() {
        let requestCount = Mutex(0)

        mock.on("POST", "/Items/current/PlaybackInfo") { request in
            let session = requestCount.withLock { count in
                count += 1

                return "session-\(count)"
            }
            let streams: [[String: Any]] = [
                ["Index": 1, "Type": "Audio", "DisplayTitle": "English", "IsDefault": true],
                ["Index": 2, "Type": "Audio", "DisplayTitle": "Japanese"],
                ["Index": 3, "Type": "Subtitle", "DisplayTitle": "Dutch"],
            ]
            var source: [String: Any] = ["Id": "ms", "MediaStreams": streams]

            if request.json["EnableDirectPlay"] as? Bool == false {
                source["TranscodingUrl"] = "/master.m3u8"
            } else {
                source["Container"] = "mp4"
                source["SupportsDirectPlay"] = true
            }

            return .json(["MediaSources": [source], "PlaySessionId": session])
        }
    }

    /// The next item: direct play when the request allows it, HLS otherwise.
    private func routeNextNegotiation() {
        mock.on("POST", "/Items/next/PlaybackInfo") { request in
            var source: [String: Any] = ["Id": "ms-next"]

            if request.json["EnableDirectPlay"] as? Bool == false {
                source["TranscodingUrl"] = "/next.m3u8"
            } else {
                source["Container"] = "mp4"
                source["SupportsDirectPlay"] = true
            }

            return .json(["MediaSources": [source], "PlaySessionId": "session-next"])
        }
    }

    private func negotiations() -> [[String: Any]] {
        reported("/Items/current/PlaybackInfo")
    }

    /// Waits for the source after `source` to be ready.
    private func nextSource(of model: PlaybackModel, after source: PlaybackSource?) async -> PlaybackSource? {
        await eventually { model.source != nil && model.source != source }

        return model.source
    }

    @Test func fallsBackFromDirectPlayToHlsAtTheSamePosition() async throws {
        routeNegotiation()

        let model = try start(resumeAt: 42)
        let direct = await nextSource(of: model, after: nil)

        #expect(direct?.playMethod == .directPlay)

        model.playerFailed("Unable to play this video.", position: 43)

        let hls = await nextSource(of: model, after: direct)

        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }

        #expect(hls?.playMethod == .transcode)
        #expect(hls?.media.resumePositionSeconds == 43)
        #expect(negotiations().last?["AllowVideoStreamCopy"] as? Bool == true)
        #expect(reported("/Sessions/Playing/Stopped").first?["Failed"] as? Bool == true)
        #expect(model.session.currentMedia?.resumePositionSeconds == 43)
    }

    @Test func stopsCopyingAudioThenVideoThenShowsTheFailure() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        model.playerFailed("Unable to play this video.", position: nil)

        let remux = await nextSource(of: model, after: direct)

        model.playerFailed("Unable to play this video.", position: nil)

        // Audio goes first: far cheaper for the server to re-encode than video.
        let reencodedAudio = await nextSource(of: model, after: remux)

        #expect(negotiations().last?["AllowAudioStreamCopy"] as? Bool == false)
        #expect(negotiations().last?["AllowVideoStreamCopy"] as? Bool == true)

        model.playerFailed("Unable to play this video.", position: nil)

        let reencoded = await nextSource(of: model, after: reencodedAudio)

        #expect(negotiations().last?["AllowAudioStreamCopy"] as? Bool == false)
        #expect(negotiations().last?["AllowVideoStreamCopy"] as? Bool == false)
        #expect(reencoded?.playMethod == .transcode)

        model.playerFailed("Unable to play this video.", position: nil)

        #expect(model.state == .failed("Unable to play this video."))
        #expect(negotiations().count == 4)
    }

    @Test func requestsTheSameKindOfSourceAfterAFailureMidPlayback() async throws {
        routeNegotiation()

        let model = try start()
        let first = await nextSource(of: model, after: nil)

        model.playerTimeUpdated(position: 600)
        model.playerFailed("The network connection was lost.", position: 605)

        let second = await nextSource(of: model, after: first)

        #expect(second?.playMethod == .directPlay)
        #expect(second?.media.resumePositionSeconds == 605)
    }

    @Test func keepsTheResumePositionWhenTheFailedPlayerReportsNone() async throws {
        routeNegotiation()

        let model = try start(resumeAt: 42)
        let first = await nextSource(of: model, after: nil)

        model.playerFailed("Unable to play this video.", position: 0)

        let second = await nextSource(of: model, after: first)

        #expect(second?.media.resumePositionSeconds == 42)
    }

    @Test func triesAgainFromWherePlaybackStopped() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 500) }

        let model = try start(resumeAt: 42)

        await eventually { model.state != .loading }
        routeNegotiation()
        model.retry()

        let source = await nextSource(of: model, after: nil)

        #expect(source?.media.resumePositionSeconds == 42)
    }

    @Test func ignoresAFailureWithoutASource() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.state != .loading }
        model.playerFailed("Unable to play this video.", position: 1)

        #expect(model.state == .failed("The Jellyfin server returned an error (500)."))
    }

    @Test func switchesAudioThroughHlsFromTheCurrentPosition() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        model.selectAudioTrack(2, at: 50)

        let hls = await nextSource(of: model, after: direct)
        let request = try #require(negotiations().last)

        #expect(hls?.playMethod == .transcode)
        #expect(hls?.selectedAudioIndex == 2)
        #expect(hls?.media.resumePositionSeconds == 50)
        #expect(request["AudioStreamIndex"] as? Int == 2)
        #expect(request["MediaSourceId"] as? String == "ms")
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }
        // Switching is not a failure.
        #expect(reported("/Sessions/Playing/Stopped").first?["Failed"] as? Bool != true)
    }

    @Test func movesADirectSourceToHlsWhenExternalPlaybackStarts() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        #expect(direct?.playMethod == .directPlay)

        model.externalPlaybackChanged(isActive: true, position: 75)

        let hls = await nextSource(of: model, after: direct)
        let request = try #require(negotiations().last)

        #expect(hls?.playMethod == .transcode)
        #expect(hls?.media.resumePositionSeconds == 75)
        #expect(hls?.selectedAudioIndex == 1)
        #expect(request["EnableDirectPlay"] as? Bool == false)
        #expect(request["MediaSourceId"] as? String == "ms")
        #expect(request["AudioStreamIndex"] as? Int == 1)
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty && reported("/Sessions/Playing").count == 2 }
        // Moving to HLS is not a failure, and the old source stops at the position.
        #expect(reported("/Sessions/Playing/Stopped").first?["Failed"] as? Bool != true)
        #expect(reported("/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int == 750_000_000)
        #expect(reported("/Sessions/Playing").last?["PlayMethod"] as? String == "Transcode")
    }

    @Test func leavesAnHlsSourceAloneWhenExternalPlaybackStarts() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        model.selectAudioTrack(2, at: 10)

        let hls = await nextSource(of: model, after: direct)
        let negotiated = negotiations().count

        model.externalPlaybackChanged(isActive: true, position: 20)
        try await Task.sleep(for: .milliseconds(100))

        #expect(model.source == hls)
        #expect(negotiations().count == negotiated)
    }

    @Test func negotiatesLaterItemsWithoutDirectPlayWhileExternalPlaybackIsActive() async throws {
        routeNegotiation()
        routeNextNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        model.externalPlaybackChanged(isActive: true, position: 5)
        _ = await nextSource(of: model, after: direct)
        model.playUpNext(at: 6)
        await eventually { model.media.itemId == "next" && model.source != nil }

        let next = try #require(reported("/Items/next/PlaybackInfo").last)

        #expect(next["EnableDirectPlay"] as? Bool == false)
        #expect(next["EnableDirectStream"] as? Bool == false)
    }

    @Test func prefetchesTheNextSourceWithoutDirectPlayWhileExternalPlaybackIsActive() async throws {
        routeNegotiation()
        routeNextNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        model.externalPlaybackChanged(isActive: true, position: 5)
        _ = await nextSource(of: model, after: direct)
        model.playerTick(position: 970, duration: 1000)
        await eventually { model.hasPrefetchedSource }

        let prefetch = try #require(reported("/Items/next/PlaybackInfo").last)

        #expect(prefetch["EnableDirectPlay"] as? Bool == false)
    }

    @Test func dropsAPrefetchedDirectSourceWhenExternalPlaybackStarts() async throws {
        routeNegotiation()
        routeNextNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        model.playerTick(position: 970, duration: 1000)
        await eventually { model.hasPrefetchedSource }

        // The prefetched source is direct play, which a receiver cannot fetch.
        model.externalPlaybackChanged(isActive: true, position: 971)
        _ = await nextSource(of: model, after: direct)

        #expect(!model.hasPrefetchedSource)
    }

    @Test func negotiatesNormallyAgainOnceExternalPlaybackStops() async throws {
        routeNegotiation()
        routeNextNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        model.externalPlaybackChanged(isActive: true, position: 5)

        let hls = await nextSource(of: model, after: direct)

        model.externalPlaybackChanged(isActive: false, position: 8)
        try await Task.sleep(for: .milliseconds(100))

        // The current item is left as it is.
        #expect(model.source == hls)

        model.playUpNext(at: 9)
        await eventually { model.media.itemId == "next" && model.source != nil }

        #expect(reported("/Items/next/PlaybackInfo").last?["EnableDirectPlay"] as? Bool == true)
    }

    @Test func switchesSubtitlesOnAndOffKeepingTheAudio() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        model.selectAudioTrack(2, at: 1)

        let japanese = await nextSource(of: model, after: direct)

        model.selectSubtitleTrack(3, at: 2)

        let subtitled = await nextSource(of: model, after: japanese)

        #expect(subtitled?.selectedSubtitle?.displayTitle == "Dutch")
        #expect(subtitled?.selectedAudioIndex == 2)

        model.selectSubtitleTrack(nil, at: 3)

        let off = await nextSource(of: model, after: subtitled)

        #expect(off?.selectedSubtitleIndex == nil)
        #expect(negotiations().last?["SubtitleStreamIndex"] as? Int == -1)
    }

    @Test func ignoresSelectingTheTrackAlreadyPlaying() async throws {
        routeNegotiation()

        let model = try start()

        await eventually { model.source != nil }
        model.selectAudioTrack(1, at: 1)
        model.selectSubtitleTrack(nil, at: 1)

        #expect(model.source != nil)
        #expect(negotiations().count == 1)
    }

    @Test func startsTheNextItemWithoutTheFallbacksOfThePreviousOne() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        model.playerFailed("Unable to play this video.", position: nil)
        _ = await nextSource(of: model, after: direct)
        model.playerDidPlayToEnd(position: 100)
        await eventually { model.media.itemId == "next" && model.source != nil }

        #expect(model.source?.playMethod == .directPlay)
        #expect(mock.requests("POST", "/Items/next/PlaybackInfo").first?.json["EnableDirectPlay"] as? Bool == true)
    }

    @Test func showsUpNextOnlyInTheFinalThirtySeconds() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }

        model.playerTick(position: 60, duration: 100)
        #expect(model.upNext == nil)

        #expect(model.upNextCountdownProgress == nil)

        model.playerTick(position: 75, duration: 100)
        #expect(model.upNext?.itemId == "next")
        #expect(model.upNextCountdownProgress == 25.0 / 30)
    }

    @Test func prefetchesTheUpNextSourceAndAutoplaysOnNaturalEnd() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        model.playerTick(position: 80, duration: 100)
        await eventually { model.hasPrefetchedSource }

        model.playerDidPlayToEnd(position: 100)

        #expect(model.media.itemId == "next")
        #expect(model.source?.media.itemId == "next")
        #expect(model.session.currentMedia?.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.recentCompletedSeriesIds == ["show"])
        #expect(model.session.queue.lastActiveItemId == nil)

        await eventually { reported("/Sessions/Playing").count == 2 }

        // The prefetched source was consumed: no second PlaybackInfo lookup.
        #expect(mock.requests("POST", "/Items/next/PlaybackInfo").count == 1)

        let order = mock.requests.filter { $0.path.hasPrefix("/Sessions/Playing") && $0.path != "/Sessions/Playing/Progress" }

        #expect(order.map(\.path) == ["/Sessions/Playing", "/Sessions/Playing/Stopped", "/Sessions/Playing"])
        #expect(order[1].json["PositionTicks"] as? Int == 1_000_000_000)
        #expect(order[2].json["ItemId"] as? String == "next")
    }

    @Test func autoplaysWhenNaturalEndFiresBeforeTheNextLookupResolves() async throws {
        let release = Mutex(false)

        mock.on("GET", "/Items") { _ in
            while !release.withLock({ $0 }) {
                Thread.sleep(forTimeInterval: 0.005)
            }

            return .json(items([item("current", type: "Movie"), item("next", type: "Movie")]))
        }

        let model = try start()

        await eventually { model.source != nil }
        model.playerDidPlayToEnd(position: 100)
        #expect(model.media.itemId == "current")

        release.withLock { $0 = true }
        await eventually { model.media.itemId == "next" }
        await eventually { model.source?.media.itemId == "next" }
    }

    @Test func keepsTheEndedItemWhenThereIsNoNextMedia() async throws {
        mock.on("GET", "/Items", json: items([item("current", type: "Movie")]))

        let model = try start()

        await eventually { model.source != nil }
        try await Task.sleep(for: .milliseconds(30))
        model.playerDidPlayToEnd(position: 100)

        #expect(model.media.itemId == "current")
        #expect(model.nextMedia == nil)
    }

    @Test func playsUpNextWhenPressedAndPersistsTheInterruptedItemAsLastActive() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        model.playerTick(position: 80, duration: 100)
        model.playUpNext(at: 81)

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.lastActiveItemId == "current")
        #expect(model.session.queue.recentCompletedItemIds.isEmpty)
    }

    @Test func reportsProgressPauseAndResume() async throws {
        let model = try start()

        await eventually { model.source != nil }
        model.playerTimeUpdated(position: 10)
        model.playerPlayingChanged(isPlaying: false, position: 12)
        model.playerPlayingChanged(isPlaying: true, position: 12)
        await eventually { reported("/Sessions/Playing/Progress").count == 3 }

        #expect(reported("/Sessions/Playing/Progress").map { $0["IsPaused"] as? Bool } == [false, true, false])
        #expect(reported("/Sessions/Playing/Progress").map { $0["PositionTicks"] as? Int } == [100_000_000, 120_000_000, 120_000_000])
    }

    @Test func persistsLastActiveOncePerItemWhilePartiallyWatched() async throws {
        let model = try start()

        await eventually { model.source != nil }
        model.playerPlayingChanged(isPlaying: false, position: 0)
        #expect(model.session.queue.lastActiveItemId == nil)

        model.playerPlayingChanged(isPlaying: false, position: 30)
        #expect(model.session.queue.lastActiveItemId == "current")
        #expect(fixture.storedQueues != nil)

        // A repeat pause of the same item skips the write entirely.
        model.session.updateQueue { $0.lastActiveItemId = "sentinel" }
        model.playerPlayingChanged(isPlaying: false, position: 40)

        #expect(model.session.queue.lastActiveItemId == "sentinel")
    }

    @Test func reportsStopOnceWithTheLastPositionWhenLeavingPlayback() async throws {
        let model = try start()

        await eventually { model.source != nil }
        model.stop(at: 55)
        model.stop(at: 60)
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }
        try await Task.sleep(for: .milliseconds(20))

        #expect(reported("/Sessions/Playing/Stopped").count == 1)
        #expect(reported("/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int == 550_000_000)
        #expect(model.session.queue.lastActiveItemId == "current")
        // Preview offers Resume from where playback was left.
        #expect(model.session.currentMedia?.resumePositionSeconds == 55)
    }

    @Test func keepsPlayingWhenReportingFails() async throws {
        mock.on("POST", "/Sessions/Playing") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.source != nil }
        await eventually { !reported("/Sessions/Playing").isEmpty }

        #expect(model.state == .ready(model.source!))
    }

    @Test func promptsToSkipTheIntroWhileInsideIt() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 5, duration: 100)
        #expect(model.skipPrompt == nil)

        model.playerTick(position: 12, duration: 100)
        #expect(model.skipPrompt == PlaybackModel.SkipPrompt(title: "Skip Intro", targetSeconds: 40))

        model.playerTick(position: 39.5, duration: 100)
        #expect(model.skipPrompt == nil)
    }

    @Test func countsDownIntoTheCreditsAndThenAdvancesAsFinished() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 80, duration: 100)
        #expect(model.upNext == nil)

        model.playerTick(position: 91, duration: 100)
        #expect(model.isInCredits)
        #expect(model.upNext?.itemId == "next")
        #expect(model.upNextCountdown == 9)
        #expect(model.upNextCountdownProgress == 0.9)

        model.playerTick(position: 100.5, duration: 101)

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.lastActiveItemId == nil)
    }

    @Test func anOutroWithMoreOfTheItemAfterItIsSkippedNotAdvancedFrom() async throws {
        mock.on(
            "GET", "/MediaSegments/current",
            json: items([
                ["Type": "Outro", "StartTicks": 500_000_000, "EndTicks": 600_000_000],
                ["Type": "Outro", "StartTicks": 900_000_000, "EndTicks": 1_000_000_000],
            ])
        )

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 55, duration: 100)
        #expect(model.skipPrompt == PlaybackModel.SkipPrompt(title: "Skip Credits", targetSeconds: 60))
        #expect(model.isInCredits == false)
        #expect(model.upNext == nil)

        model.playerTick(position: 65, duration: 100)
        #expect(model.skipPrompt == nil)
        #expect(model.media.itemId == "current")

        model.playerTick(position: 91, duration: 100)
        #expect(model.isInCredits)
        #expect(model.skipPrompt == nil)
        #expect(model.upNextCountdown == 9)
    }

    @Test func withoutAnOutroAtTheEndUpNextIsTheFinalSeconds() async throws {
        mock.on("GET", "/MediaSegments/current", json: items([["Type": "Outro", "StartTicks": 500_000_000, "EndTicks": 600_000_000]]))

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 80, duration: 100)
        #expect(model.isInCredits == false)
        #expect(model.upNextCountdown == 20)
    }

    @Test func aPendingScrubStopsTheCreditsCountdown() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 91, duration: 100)
        #expect(model.upNextCountdown == 9)

        model.scrubbingChanged(true)
        #expect(model.upNextCountdown == nil)

        model.playerTick(position: 100.5, duration: 101)

        #expect(model.media.itemId == "current")
        #expect(model.upNext?.itemId == "next")
        #expect(model.upNextCountdown == nil)
        #expect(model.session.queue.recentCompletedItemIds.isEmpty)

        // Committed back before the credits: nothing to count down.
        model.scrubbingChanged(false)
        model.playerTick(position: 50, duration: 101)

        #expect(model.media.itemId == "current")
        #expect(model.upNext == nil)
    }

    @Test func endingAScrubInTheCreditsCountsFromTheRealPosition() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.scrubbingChanged(true)
        model.playerTick(position: 92, duration: 100)
        #expect(model.upNextCountdown == nil)

        model.scrubbingChanged(false)
        model.playerTick(position: 93, duration: 100)
        #expect(model.upNextCountdown == 7)
    }

    @Test func theNaturalEndAdvancesDuringAScrub() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.scrubbingChanged(true)
        model.playerDidPlayToEnd(position: 100)

        #expect(model.media.itemId == "next")
    }

    @Test func watchCreditsHidesUpNextUntilTheNaturalEnd() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 91, duration: 100)
        model.watchCredits()
        model.playerTick(position: 99, duration: 100)

        #expect(model.upNext == nil)
        #expect(model.upNextCountdown == nil)
        #expect(model.media.itemId == "current")

        model.playerDidPlayToEnd(position: 100)

        #expect(model.media.itemId == "next")
    }

    @Test func upNextDuringTheCreditsCountsAsFinished() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        try await Task.sleep(for: .milliseconds(30))

        model.playerTick(position: 92, duration: 100)
        model.playUpNext(at: 92)

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.lastActiveItemId == nil)
    }

    @Test func countsDownTheFinalSecondsWithoutSegments() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }

        model.playerTick(position: 91.2, duration: 100)

        #expect(model.isInCredits == false)
        #expect(model.upNextCountdown == 9)
    }
    /// Trickplay for the current item's `source`, on the item lookup that asks
    /// for it; `status` fails that lookup instead.
    private func routeTrickplay(source: String = "source-current", status: Int = 200) {
        let info: [String: Any] = ["Width": 320, "Height": 180, "TileWidth": 10, "TileHeight": 10, "ThumbnailCount": 100, "Interval": 10_000]
        let queue = MockJellyfin.Response.json(items([item("current", type: "Movie"), item("next", type: "Movie")]))
        let trickplay = MockJellyfin.Response.json(items([item("current", type: "Movie", extra: ["Trickplay": [source: ["320": info]]])]), status: status)

        mock.on("GET", "/Items") { request in
            request.values("fields").contains("Trickplay") ? trickplay : queue
        }
    }

    private func trickplayLookups() -> [MockJellyfin.Request] {
        mock.requests("GET", "/Items").filter { $0.values("fields").contains("Trickplay") }
    }

    @Test func loadsTheTrickplayManifestForTheReadySource() async throws {
        routeTrickplay()

        let model = try start()

        await eventually { model.trickplay != nil }

        #expect(model.trickplay?.itemId == "current")
        #expect(model.trickplay?.mediaSourceId == "source-current")
        #expect(model.trickplay?.thumbnailCount == 100)
        #expect(trickplayLookups().map { $0.values("ids") } == [["current"]])
    }

    @Test func playsWithoutAPreviewWhenTheTrickplayLookupFails() async throws {
        routeTrickplay(status: 500)

        let model = try start()

        await eventually { model.source != nil && trickplayLookups().count == 1 }
        try await Task.sleep(for: .milliseconds(30))

        #expect(model.trickplay == nil)
        #expect(model.source != nil)
    }

    @Test func keepsTheManifestThroughATrackSwitch() async throws {
        routeNegotiation()
        routeTrickplay(source: "ms")

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.trickplay != nil }
        model.selectAudioTrack(2, at: 50)
        _ = await nextSource(of: model, after: direct)

        #expect(model.trickplay?.mediaSourceId == "ms")
        #expect(trickplayLookups().count == 1)
    }

    @Test func dropsTheManifestWhenTheItemChanges() async throws {
        routeTrickplay()

        let model = try start()

        await eventually { model.trickplay != nil && model.nextMedia != nil }
        model.playUpNext(at: 50)

        #expect(model.trickplay == nil)
        await eventually { model.source?.media.itemId == "next" && trickplayLookups().count == 2 }
        try await Task.sleep(for: .milliseconds(30))

        // The server has trickplay for the previous item only.
        #expect(trickplayLookups().last?.values("ids") == ["next"])
        #expect(model.trickplay == nil)
    }
}
