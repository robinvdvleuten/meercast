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
        await eventually { mock.requests("POST", "/Items/next/PlaybackInfo").count == 1 }
        try await Task.sleep(for: .milliseconds(20))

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
}
