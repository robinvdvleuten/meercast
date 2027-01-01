import Foundation
import Observation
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

        let probeCount = Mutex(0)

        mock.on("GET", "/Playback/BitrateTest") { request in
            let attempt = probeCount.withLock { count in
                count += 1
                return count
            }

            if attempt == 1 {
                return MockJellyfin.Response(body: Data(count: Int(request.value("size") ?? "") ?? 0))
            }

            return MockJellyfin.Response(status: 500)
        }

        let session = try #require(fixture.sessions().session)

        await PreviewModel(session: session).loadIfNeeded()
        await eventually { mock.requests("GET", "/Playback/BitrateTest").count >= 1 }
        // Wait for the measurement task to finish before playback joins it.
        await session.client.prepareForPlayback()

        let probesAfterWarmup = mock.requests("GET", "/Playback/BitrateTest").count

        _ = try await session.client.playbackSource(for: try #require(session.currentMedia))

        #expect(mock.requests("GET", "/Playback/BitrateTest").count == probesAfterWarmup)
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

        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 1_000))
        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 60, now: { clock.withLock { $0 } })

        session.currentMedia = CurrentMedia(itemId: "old", title: "Old")
        clock.withLock { $0 = $0.addingTimeInterval(61) }
        await preview.refreshIfStale()

        #expect(session.currentMedia?.itemId == "watched-elsewhere")
    }

    @Test func leavesARecentSuggestionAlone() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        routeResume("other")

        let clock = Mutex(Date(timeIntervalSinceReferenceDate: 1_000))
        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session, staleAfter: 60, now: { clock.withLock { $0 } })

        session.currentMedia = CurrentMedia(itemId: "kept", title: "Kept")
        clock.withLock { $0 = $0.addingTimeInterval(30) }
        await preview.refreshIfStale()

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
        let preview = PreviewModel(session: session, connectionRetryDelays: [.seconds(2), .seconds(4)], sleep: { _ in })

        await preview.loadIfNeeded()

        #expect(session.currentMedia?.itemId == "resume")
        #expect(preview.loadError == nil)
    }

    @Test func givesUpOnConnectionFailuresAfterTheRetries() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in .failing(.cannotConnectToHost) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session), connectionRetryDelays: [.seconds(2)], sleep: { _ in })

        await preview.loadIfNeeded()

        #expect(mock.requests("GET", "/UserItems/Resume").count == 2)
        #expect(preview.loadError != nil)
    }

    @Test func doesNotMakeTheUserWaitAgainAfterATimeout() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/UserItems/Resume") { _ in .failing(.timedOut) }

        let preview = PreviewModel(session: try #require(fixture.sessions().session), connectionRetryDelays: [.seconds(2)], sleep: { _ in })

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

    @Test func asksForSignInAndClearsMediaWhenShuffleGetsUnauthorized() async throws {
        fixture.seed(serverUrl: mock.serverUrl)
        mock.on("GET", "/Items") { _ in MockJellyfin.Response(status: 401) }

        let session = try #require(fixture.sessions().session)
        let preview = PreviewModel(session: session)

        session.currentMedia = CurrentMedia(itemId: "a", title: "A")
        await preview.shuffle()

        #expect(session.currentMedia == nil)
        #expect(preview.requiresSignIn)
    }
}

@MainActor
@Suite struct PlaybackModelTests {
    let mock = MockJellyfin()
    let fixture = SessionFixture()
    let sessions: SessionModel
    private let engine = SpyPlayerEngine()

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

        let model = PlaybackModel(session: session, media: media, engine: engine)

        model.start()

        return model
    }

    private func reported(_ path: String) -> [[String: Any]] {
        mock.requests("POST", path).map(\.json)
    }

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
                ["Index": 3, "Type": "Subtitle", "DisplayTitle": "Dutch", "IsTextSubtitleStream": true],
                ["Index": 4, "Type": "Subtitle", "DisplayTitle": "External SRT", "IsExternal": true, "IsTextSubtitleStream": true],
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

    private func negotiations() -> [[String: Any]] {
        reported("/Items/current/PlaybackInfo")
    }

    private func nextSource(of model: PlaybackModel, after source: PlaybackSource?) async -> PlaybackSource? {
        await eventually { model.source != nil && model.source != source }

        return model.source
    }

    private func waitForSegmentsLoaded(on model: PlaybackModel) async {
        await eventually {
            engine.emit(.tick(position: 15, duration: 100))
            return model.skipPrompt != nil
        }
    }

    @Test func startsTheCurrentMediaAndReportsStartFromItsResumePosition() async throws {
        let model = try start(resumeAt: 42)

        await eventually { model.source != nil && model.nextMedia != nil }
        await eventually { !reported("/Sessions/Playing").isEmpty }

        #expect(model.source?.playMethod == .directPlay)
        #expect(model.nextMedia?.itemId == "next")
        #expect(engine.loadedSources.count == 1)
        #expect(reported("/Sessions/Playing").first?["PositionTicks"] as? Int == 420_000_000)
        #expect(reported("/Sessions/Playing").first?["PlayMethod"] as? String == "DirectPlay")
    }

    @Test func showsPlaybackSourceFailures() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.state != .loading }

        #expect(model.state == .failed("The Jellyfin server returned an error (500)."))
        #expect(model.isFailed)
    }

    @Test func flagsARejectedTokenWhenTheSourceLookupFails() async throws {
        mock.on("POST", "/Items/current/PlaybackInfo") { _ in MockJellyfin.Response(status: 401) }

        let model = try start()

        await eventually { model.state != .loading }

        #expect(model.state == .failed("The Jellyfin session is no longer valid. Sign in again."))
        #expect(model.requiresSignIn)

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

    @Test func fallsBackFromDirectPlayToHlsAtTheSamePosition() async throws {
        routeNegotiation()

        let model = try start(resumeAt: 42)
        let direct = await nextSource(of: model, after: nil)

        #expect(direct?.playMethod == .directPlay)

        engine.emit(.failed(message: "Unable to play this video.", position: 43))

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

        engine.emit(.failed(message: "Unable to play this video.", position: nil))

        let remux = await nextSource(of: model, after: direct)

        engine.emit(.failed(message: "Unable to play this video.", position: nil))

        let reencodedAudio = await nextSource(of: model, after: remux)

        #expect(negotiations().last?["AllowAudioStreamCopy"] as? Bool == false)
        #expect(negotiations().last?["AllowVideoStreamCopy"] as? Bool == true)

        engine.emit(.failed(message: "Unable to play this video.", position: nil))

        let reencoded = await nextSource(of: model, after: reencodedAudio)

        #expect(negotiations().last?["AllowAudioStreamCopy"] as? Bool == false)
        #expect(negotiations().last?["AllowVideoStreamCopy"] as? Bool == false)
        #expect(reencoded?.playMethod == .transcode)

        engine.emit(.failed(message: "Unable to play this video.", position: nil))

        #expect(model.state == .failed("Unable to play this video."))
        #expect(negotiations().count == 4)
    }

    @Test func requestsTheSameKindOfSourceAfterAFailureMidPlayback() async throws {
        routeNegotiation()

        let model = try start()
        let first = await nextSource(of: model, after: nil)

        engine.emit(.reportingTick(position: 600))
        engine.emit(.failed(message: "The network connection was lost.", position: 605))

        let second = await nextSource(of: model, after: first)

        #expect(second?.playMethod == .directPlay)
        #expect(second?.media.resumePositionSeconds == 605)
    }

    @Test func keepsTheResumePositionWhenTheFailedPlayerReportsNone() async throws {
        routeNegotiation()

        let model = try start(resumeAt: 42)
        let first = await nextSource(of: model, after: nil)

        engine.emit(.failed(message: "Unable to play this video.", position: 0))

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
        engine.emit(.failed(message: "Unable to play this video.", position: 1))

        #expect(model.state == .failed("The Jellyfin server returned an error (500)."))
    }

    @Test func switchesEmbeddedDirectPlayTracksInPlaceThroughTheEngineWithoutReloading() async throws {
        routeNegotiation()

        let model = try start()

        await eventually { model.source != nil }
        #expect(engine.loadedSources.count == 1)

        engine.currentTime = 44
        model.selectAudioTrack(2)
        await eventually { model.source?.selectedAudioIndex == 2 }

        #expect(model.source?.playMethod == .directPlay)
        #expect(negotiations().count == 1)
        #expect(engine.nativeAudioSelections.map(\.index) == [2])

        model.selectSubtitleTrack(3)
        await eventually { model.source?.selectedSubtitleIndex == 3 }
        #expect(model.source?.playMethod == .directPlay)
        #expect(negotiations().count == 1)
        #expect(engine.nativeSubtitleSelections.map { $0?.index } == [3])

        // External subtitles cannot be selected natively and fall back to HLS.
        let beforeExternal = model.source

        model.selectSubtitleTrack(4)
        let hls = await nextSource(of: model, after: beforeExternal)

        #expect(hls?.playMethod == .transcode)
        #expect(hls?.selectedSubtitleIndex == 4)
        #expect(engine.loadedSources.count == 2)

        model.stop()
        #expect(engine.didStop)
    }

    @Test func fallsBackToHlsWhenTheEngineCannotMatchANativeTrack() async throws {
        routeNegotiation()
        engine.allowsNativeTrackSelection = false

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        engine.currentTime = 50
        model.selectAudioTrack(2)

        let hls = await nextSource(of: model, after: direct)
        let request = try #require(negotiations().last)

        #expect(hls?.playMethod == .transcode)
        #expect(hls?.selectedAudioIndex == 2)
        #expect(hls?.media.resumePositionSeconds == 50)
        #expect(request["AudioStreamIndex"] as? Int == 2)
        #expect(request["MediaSourceId"] as? String == "ms")
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }
        #expect(reported("/Sessions/Playing/Stopped").first?["Failed"] as? Bool != true)
    }

    @Test func drivesSkipSeeksAndEventsThroughTheAttachedEngine() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil }
        await waitForSegmentsLoaded(on: model)

        #expect(model.skipPrompt == PlaybackModel.SkipPrompt(title: "Skip Intro", targetSeconds: 40))

        model.skipActiveSegment()
        #expect(engine.seekedPositions == [40])
    }

    @Test func switchesSubtitlesOnAndOffKeepingTheAudio() async throws {
        routeNegotiation()
        engine.allowsNativeTrackSelection = false

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        engine.currentTime = 1
        model.selectAudioTrack(2)

        let japanese = await nextSource(of: model, after: direct)

        engine.currentTime = 2
        model.selectSubtitleTrack(3)

        let subtitled = await nextSource(of: model, after: japanese)

        #expect(subtitled?.selectedSubtitle?.displayTitle == "Dutch")
        #expect(subtitled?.selectedAudioIndex == 2)

        engine.currentTime = 3
        model.selectSubtitleTrack(nil)

        let off = await nextSource(of: model, after: subtitled)

        #expect(off?.selectedSubtitleIndex == nil)
        #expect(negotiations().last?["SubtitleStreamIndex"] as? Int == -1)
    }

    @Test func ignoresSelectingTheTrackAlreadyPlaying() async throws {
        routeNegotiation()

        let model = try start()

        await eventually { model.source != nil }
        model.selectAudioTrack(1)
        model.selectSubtitleTrack(nil)

        #expect(model.source != nil)
        #expect(negotiations().count == 1)
    }

    @Test func startsTheNextItemWithoutTheFallbacksOfThePreviousOne() async throws {
        routeNegotiation()

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.nextMedia != nil }
        engine.emit(.failed(message: "Unable to play this video.", position: nil))
        _ = await nextSource(of: model, after: direct)
        engine.emit(.ended(position: 100))
        await eventually { model.media.itemId == "next" && model.source != nil }

        #expect(model.source?.playMethod == .directPlay)
        #expect(mock.requests("POST", "/Items/next/PlaybackInfo").first?.json["EnableDirectPlay"] as? Bool == true)
    }

    @Test func showsUpNextOnlyInTheFinalThirtySeconds() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }

        engine.emit(.tick(position: 60, duration: 100))
        #expect(model.upNext == nil)
        #expect(model.upNextCountdownProgress == nil)

        engine.emit(.tick(position: 75, duration: 100))
        #expect(model.upNext?.itemId == "next")
        #expect(!model.isInCredits)
        #expect(model.upNextCountdownProgress == 25.0 / 30)
    }

    @Test func prefetchesTheUpNextSourceAndAutoplaysOnNaturalEnd() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        engine.emit(.tick(position: 80, duration: 100))
        await eventually { model.hasPrefetchedSource }

        engine.emit(.ended(position: 100))

        #expect(model.media.itemId == "next")
        #expect(model.source?.media.itemId == "next")
        #expect(model.session.currentMedia?.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.recentCompletedSeriesIds == ["show"])
        #expect(model.session.queue.lastActiveItemId == nil)

        await eventually { reported("/Sessions/Playing").count == 2 }
        #expect(mock.requests("POST", "/Items/next/PlaybackInfo").count == 1)

        let order = mock.requests.filter { $0.path.hasPrefix("/Sessions/Playing") && $0.path != "/Sessions/Playing/Progress" }

        #expect(order.map(\.path) == ["/Sessions/Playing", "/Sessions/Playing/Stopped", "/Sessions/Playing"])
        #expect(order[1].json["PositionTicks"] as? Int == 1_000_000_000)
        #expect(order[2].json["ItemId"] as? String == "next")
    }

    @Test func autoplaysWhenNaturalEndFiresBeforeTheNextLookupResolves() async throws {
        let gate = DispatchSemaphore(value: 0)

        mock.on("GET", "/Items") { _ in
            gate.wait()
            return .json(items([item("current", type: "Movie"), item("next", type: "Movie")]))
        }

        let model = try start()

        await eventually { model.source != nil }
        engine.emit(.ended(position: 100))
        #expect(model.media.itemId == "current")

        gate.signal()
        await eventually { model.media.itemId == "next" }
        await eventually { model.source?.media.itemId == "next" }
    }

    @Test func keepsTheEndedItemWhenThereIsNoNextMedia() async throws {
        mock.on("GET", "/Items", json: items([item("current", type: "Movie")]))

        let model = try start()

        await eventually { model.source != nil && mock.requests("GET", "/Items").contains { !$0.values("fields").contains("Trickplay") } }
        engine.emit(.ended(position: 100))
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }

        #expect(model.media.itemId == "current")
        #expect(model.nextMedia == nil)
    }

    @Test func playsUpNextWhenPressedAndPersistsTheInterruptedItemAsLastActive() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        engine.emit(.tick(position: 80, duration: 100))
        engine.currentTime = 81
        model.playUpNext()

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.lastActiveItemId == "current")
        #expect(model.session.queue.recentCompletedItemIds.isEmpty)
    }

    @Test func reportsProgressPauseAndResume() async throws {
        let model = try start()

        await eventually { model.source != nil }
        engine.emit(.reportingTick(position: 10))
        engine.emit(.playingChanged(isPlaying: false, position: 12))
        engine.emit(.playingChanged(isPlaying: true, position: 12))
        await eventually { reported("/Sessions/Playing/Progress").count == 3 }

        #expect(reported("/Sessions/Playing/Progress").map { $0["IsPaused"] as? Bool } == [false, true, false])
        #expect(reported("/Sessions/Playing/Progress").map { $0["PositionTicks"] as? Int } == [100_000_000, 120_000_000, 120_000_000])
    }

    @Test func persistsLastActiveOncePerItemWhilePartiallyWatched() async throws {
        let model = try start()

        await eventually { model.source != nil }
        engine.emit(.playingChanged(isPlaying: false, position: 0))
        #expect(model.session.queue.lastActiveItemId == nil)

        engine.emit(.playingChanged(isPlaying: false, position: 30))
        #expect(model.session.queue.lastActiveItemId == "current")
        #expect(fixture.storedQueues != nil)

        model.session.updateQueue { $0.lastActiveItemId = "sentinel" }
        engine.emit(.playingChanged(isPlaying: false, position: 40))

        #expect(model.session.queue.lastActiveItemId == "sentinel")
    }

    @Test func reportsStopOnceWithTheLastPositionWhenLeavingPlayback() async throws {
        let model = try start()

        await eventually { model.source != nil }
        engine.currentTime = 55
        model.stop()
        engine.currentTime = 60
        model.stop()
        await eventually { !reported("/Sessions/Playing/Stopped").isEmpty }

        #expect(reported("/Sessions/Playing/Stopped").count == 1)
        #expect(reported("/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int == 550_000_000)
        #expect(model.session.queue.lastActiveItemId == "current")
        #expect(model.session.currentMedia?.resumePositionSeconds == 55)
    }

    @Test func keepsPlayingWhenReportingFails() async throws {
        mock.on("POST", "/Sessions/Playing") { _ in MockJellyfin.Response(status: 500) }

        let model = try start()

        await eventually { model.source != nil }
        await eventually { !reported("/Sessions/Playing").isEmpty }

        #expect(model.source != nil)
    }

    @Test func countsDownIntoTheCreditsAndThenAdvancesAsFinished() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        await waitForSegmentsLoaded(on: model)

        engine.emit(.tick(position: 80, duration: 100))
        #expect(model.upNext == nil)

        engine.emit(.tick(position: 91, duration: 100))
        #expect(model.isInCredits)
        #expect(model.upNext?.itemId == "next")
        #expect(model.upNextCountdown == 9)
        #expect(model.upNextCountdownProgress == 0.9)

        engine.emit(.tick(position: 100.5, duration: 101))

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.lastActiveItemId == nil)
    }

    @Test func aPendingScrubStopsTheCreditsCountdownAndResumesWhenEnded() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        await waitForSegmentsLoaded(on: model)

        engine.emit(.tick(position: 91, duration: 100))
        #expect(model.upNextCountdown == 9)

        model.scrubbingChanged(true)
        #expect(model.upNextCountdown == nil)

        engine.emit(.tick(position: 100.5, duration: 101))
        #expect(model.media.itemId == "current")
        #expect(model.upNext?.itemId == "next")
        #expect(model.upNextCountdown == nil)
        #expect(model.session.queue.recentCompletedItemIds.isEmpty)

        model.scrubbingChanged(false)
        engine.emit(.tick(position: 93, duration: 100))
        #expect(model.upNextCountdown == 7)

        engine.emit(.tick(position: 50, duration: 100))
        #expect(model.media.itemId == "current")
        #expect(model.upNext == nil)
    }

    @Test func theNaturalEndAdvancesDuringAScrub() async throws {
        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }

        model.scrubbingChanged(true)
        engine.emit(.ended(position: 100))

        #expect(model.media.itemId == "next")
    }

    @Test func watchCreditsHidesUpNextUntilTheNaturalEnd() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        await waitForSegmentsLoaded(on: model)

        engine.emit(.tick(position: 91, duration: 100))

        let notified = Mutex(false)

        withObservationTracking {
            _ = model.upNext
        } onChange: {
            notified.withLock { $0 = true }
        }

        model.watchCredits()
        #expect(notified.withLock { $0 })
        #expect(model.upNext == nil)

        engine.emit(.tick(position: 99, duration: 100))

        #expect(model.upNext == nil)
        #expect(model.upNextCountdown == nil)
        #expect(model.media.itemId == "current")

        engine.emit(.ended(position: 100))

        #expect(model.media.itemId == "next")
    }

    @Test func upNextDuringTheCreditsCountsAsFinished() async throws {
        routeSegments()

        let model = try start()

        await eventually { model.source != nil && model.nextMedia != nil }
        await waitForSegmentsLoaded(on: model)

        engine.emit(.tick(position: 92, duration: 100))
        engine.currentTime = 92
        model.playUpNext()

        #expect(model.media.itemId == "next")
        #expect(model.session.queue.recentCompletedItemIds == ["current"])
        #expect(model.session.queue.lastActiveItemId == nil)
    }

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
        await eventually { !reported("/Sessions/Playing").isEmpty }

        #expect(model.trickplay == nil)
        #expect(model.source != nil)
    }

    @Test func keepsTheManifestThroughATrackSwitch() async throws {
        routeNegotiation()
        routeTrickplay(source: "ms")
        engine.allowsNativeTrackSelection = false

        let model = try start()
        let direct = await nextSource(of: model, after: nil)

        await eventually { model.trickplay != nil }
        engine.currentTime = 50
        model.selectAudioTrack(2)
        _ = await nextSource(of: model, after: direct)

        #expect(model.trickplay?.mediaSourceId == "ms")
        #expect(trickplayLookups().count == 1)
    }

    @Test func dropsTheManifestWhenTheItemChanges() async throws {
        routeTrickplay()

        let model = try start()

        await eventually { model.trickplay != nil && model.nextMedia != nil }
        engine.currentTime = 50
        model.playUpNext()

        #expect(model.trickplay == nil)
        await eventually { model.source?.media.itemId == "next" && trickplayLookups().count == 2 }

        #expect(trickplayLookups().last?.values("ids") == ["next"])
        #expect(model.trickplay == nil)
    }
}

@MainActor
private final class SpyPlayerEngine: PlayerEngine {
    var currentTime: Double = 0
    var isPlaying = true
    var onEvent: (@MainActor (PlayerEngineEvent) -> Void)?

    var loadedSources: [PlaybackSource] = []
    var nativeAudioSelections: [PlaybackTrack] = []
    var nativeSubtitleSelections: [PlaybackTrack?] = []
    var seekedPositions: [Double] = []
    var didStop = false
    var allowsNativeTrackSelection = true

    func emit(_ event: PlayerEngineEvent) {
        onEvent?(event)
    }

    func load(_ source: PlaybackSource) {
        loadedSources.append(source)
    }

    func selectNativeAudioTrack(_ track: PlaybackTrack) async -> Bool {
        nativeAudioSelections.append(track)
        return allowsNativeTrackSelection
    }

    func selectNativeSubtitleTrack(_ track: PlaybackTrack?) async -> Bool {
        nativeSubtitleSelections.append(track)
        return allowsNativeTrackSelection
    }

    func seek(to seconds: Double) {
        seekedPositions.append(seconds)
    }

    func stop() {
        didStop = true
        onEvent = nil
    }
}
