import Foundation
import Observation

@MainActor
@Observable
public final class PlaybackModel {
    public enum State: Equatable, Sendable {
        case loading
        case failed(String)
        case ready(PlaybackSource)

        public var isFailed: Bool {
            if case .failed = self { true } else { false }
        }
    }

    public typealias SkipPrompt = PlaybackTimeline.SkipPrompt

    public nonisolated static let reportingInterval: Duration = .seconds(10)
    public nonisolated static let tickInterval: Duration = .seconds(1)
    static let provenPlaybackSeconds = 10.0

    public let session: ActiveSession
    public private(set) var media: CurrentMedia
    public private(set) var state = State.loading
    public private(set) var nextMedia: CurrentMedia?
    public private(set) var isNearEnd = false
    public private(set) var isInCredits = false
    public private(set) var upNextCountdown: Int?
    public private(set) var upNextCountdownProgress: Double?
    public private(set) var skipPrompt: SkipPrompt?
    public private(set) var requiresSignIn = false
    public private(set) var trickplay: TrickplayManifest?

    private struct ItemScope {
        var segments: [MediaSegment] = []
        var options = PlaybackOptions()
        var trickplayMediaSourceId: String?
        var pendingNaturalEnd = false
        var prefetchItemId: String?
        var sourceTask: Task<Void, Never>?
        var nextTask: Task<Void, Never>?
        var prefetchTask: Task<Void, Never>?
        var segmentsTask: Task<Void, Never>?
        var trickplayTask: Task<Void, Never>?
        var trackSwitchTask: Task<Void, Never>?

        mutating func cancelAllTasks() {
            for task in [sourceTask, nextTask, prefetchTask, segmentsTask, trickplayTask, trackSwitchTask] {
                task?.cancel()
            }

            sourceTask = nil
            nextTask = nil
            prefetchTask = nil
            segmentsTask = nil
            trickplayTask = nil
            trackSwitchTask = nil
        }
    }

    private var creditsDismissed = false
    @ObservationIgnored private var itemScope = ItemScope()
    @ObservationIgnored private let reporter: PlaystateReporter
    @ObservationIgnored private let engine: any PlayerEngine
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var prefetchedSource: PlaybackSource?
    var hasPrefetchedSource: Bool { prefetchedSource != nil }
    @ObservationIgnored private var lastActiveWrittenItemId: String?

    public var isFailed: Bool { state.isFailed }

    public var source: PlaybackSource? {
        if case .ready(let source) = state { source } else { nil }
    }

    public var upNext: CurrentMedia? {
        isNearEnd && !creditsDismissed ? nextMedia : nil
    }

    private var client: JellyfinClient { session.client }

    public init(session: ActiveSession, media: CurrentMedia, engine: any PlayerEngine) {
        self.session = session
        self.media = media
        self.engine = engine
        self.reporter = PlaystateReporter(client: session.client)
        engine.onEvent = { [weak self] event in
            self?.handleEngineEvent(event)
        }
    }

    public func start() {
        load(media)
    }

    public func stop() {
        reporter.updatePosition(engine.currentTime)

        if let activeSource = reporter.activeSource,
            let stoppedPosition = reporter.currentPosition,
            stoppedPosition > 0,
            activeSource.media.itemId == media.itemId
        {
            carryPosition(stoppedPosition)
        }

        endReport(endedNaturally: false)
        itemScope.cancelAllTasks()
        engine.stop()
    }

    /// During the credits Up Next counts as finishing the item; earlier it is
    /// an interruption that keeps `lastActive`.
    public func playUpNext() {
        guard let nextMedia else {
            return
        }

        Log.info("play.up_next_pressed", ["itemId": nextMedia.itemId, "sourceItemId": media.itemId, "isInCredits": isInCredits])
        reporter.updatePosition(engine.currentTime)

        if isInCredits {
            finishItem()
        } else {
            playNext(nextMedia)
        }
    }

    public func skipActiveSegment() {
        guard let target = skipPrompt?.targetSeconds else {
            return
        }

        Log.info("video.skip_segment", ["targetSeconds": target])
        engine.seek(to: target)
    }

    public func watchCredits() {
        Log.info("play.watch_credits_pressed", ["itemId": media.itemId])
        creditsDismissed = true
        upNextCountdown = nil
        upNextCountdownProgress = nil
    }

    public func scrubbingChanged(_ isScrubbing: Bool) {
        self.isScrubbing = isScrubbing

        if isScrubbing {
            setIfChanged(\.upNextCountdown, nil)
            setIfChanged(\.upNextCountdownProgress, nil)
        }
    }

    // MARK: Engine events

    private func handleEngineEvent(_ event: PlayerEngineEvent) {
        switch event {
        case .reportingTick(let position):
            playerTimeUpdated(position: position)
        case .tick(let position, let duration):
            playerTick(position: position, duration: duration)
        case .playingChanged(let isPlaying, let position):
            playerPlayingChanged(isPlaying: isPlaying, position: position)
        case .ended(let position):
            playerDidPlayToEnd(position: position)
        case .failed(let message, let position):
            playerFailed(message, position: position)
        }
    }

    private func playerTimeUpdated(position: Double) {
        guard reporter.isActive else {
            return
        }

        reporter.updatePosition(position)
        reporter.progress(isPaused: false)
    }

    private func playerTick(position: Double, duration: Double?) {
        guard reporter.isActive, position.isFinite else {
            return
        }

        let snapshot = PlaybackTimeline.evaluate(
            position: position,
            duration: duration,
            segments: itemScope.segments,
            hasNextMedia: nextMedia != nil,
            isCreditsDismissed: creditsDismissed,
            isScrubbing: isScrubbing
        )

        setIfChanged(\.isNearEnd, snapshot.isNearEnd)
        setIfChanged(\.isInCredits, snapshot.isInCredits)
        setIfChanged(\.skipPrompt, snapshot.skipPrompt)
        prefetchNextSourceIfNeeded()

        if snapshot.shouldAdvanceFromCredits {
            Log.info("play.credits_autoplay_next", ["itemId": media.itemId])
            reporter.updatePosition(position)
            finishItem()
            return
        }

        setIfChanged(\.upNextCountdown, snapshot.upNextCountdown)
        setIfChanged(\.upNextCountdownProgress, snapshot.upNextCountdownProgress)
    }

    private func playerPlayingChanged(isPlaying: Bool, position: Double) {
        guard let activeSource = reporter.activeSource else {
            return
        }

        reporter.updatePosition(position)
        reporter.progress(isPaused: !isPlaying)

        if !isPlaying {
            persistLastActive(activeSource.media, position)
        }
    }

    private func playerDidPlayToEnd(position: Double) {
        guard reporter.isActive else {
            return
        }

        reporter.updatePosition(position)
        finishItem()
    }

    private func finishItem() {
        endReport(endedNaturally: true)

        let completed = media

        Log.info("play.natural_end_queue_update", ["itemId": completed.itemId, "seriesId": completed.seriesId])
        lastActiveWrittenItemId = nil
        session.updateQueue { queue in
            queue.lastActiveItemId = nil
            queue.recentCompletedItemIds = pushRecentItem(queue.recentCompletedItemIds, completed.itemId)
            queue.recentCompletedSeriesIds = pushRecentSeries(queue.recentCompletedSeriesIds, completed.seriesId)
        }

        if let nextMedia {
            Log.info("play.natural_end_autoplay_next", ["itemId": nextMedia.itemId, "sourceItemId": completed.itemId])
            playNext(nextMedia)
        } else {
            itemScope.pendingNaturalEnd = true
            Log.info("play.natural_end_waiting_for_next", ["itemId": completed.itemId])
        }
    }

    /// A source that played for `provenPlaybackSeconds` is retried as-is (the
    /// connection dropped). Otherwise climb per item: direct -> HLS -> no audio
    /// copy (cheap for the server) -> no video copy -> show `message`.
    private func playerFailed(_ message: String, position: Double?) {
        guard let source else {
            return
        }

        if let position, position > 0 {
            reporter.updatePosition(position)
        }

        let resume = reporter.currentPosition ?? source.media.resumePositionSeconds
        let hadBeenPlaying = abs(resume - source.media.resumePositionSeconds) >= Self.provenPlaybackSeconds
        let hasFallback = hadBeenPlaying || applyNextFallback(after: source)

        Log.error("play.player_failed", ["hasFallback": hasFallback, "itemId": media.itemId, "playMethod": source.playMethod.rawValue])
        endReport(endedNaturally: false, failed: true)
        carryPosition(resume)

        if hasFallback {
            reloadSource()
        } else {
            state = .failed(message)
        }
    }

    public func retry() {
        guard isFailed else {
            return
        }

        Log.info("play.retry_pressed", ["itemId": media.itemId])
        requiresSignIn = false
        reloadSource()

        if nextMedia == nil {
            itemScope.nextTask?.cancel()
            itemScope.nextTask = Task { await loadNextMedia(after: media) }
        }
    }

    // MARK: Track selection

    public func selectAudioTrack(_ index: Int) {
        guard let source, source.selectedAudioIndex != index else {
            return
        }

        let tryNative: (@MainActor () async -> Bool)? =
            if source.playMethod == .directPlay, let track = source.audioTracks.first(where: { $0.index == index }) {
                { await self.engine.selectNativeAudioTrack(track) }
            } else {
                nil
            }

        selectTrack(
            from: source,
            audio: index,
            subtitle: source.selectedSubtitleIndex,
            logDetail: ("audioIndex", index),
            tryNative: tryNative
        )
    }

    public func selectSubtitleTrack(_ index: Int?) {
        guard let source, source.selectedSubtitleIndex != index else {
            return
        }

        let track = index.flatMap { id in source.subtitleTracks.first { $0.index == id } }
        let canTryNative = source.playMethod == .directPlay && (track == nil || (track?.isExternal == false && track?.isText == true))
        let tryNative: (@MainActor () async -> Bool)? =
            if canTryNative {
                { await self.engine.selectNativeSubtitleTrack(track) }
            } else {
                nil
            }

        selectTrack(
            from: source,
            audio: source.selectedAudioIndex,
            subtitle: index,
            logDetail: ("subtitleIndex", index),
            tryNative: tryNative
        )
    }

    private func selectTrack(
        from source: PlaybackSource,
        audio: Int?,
        subtitle: Int?,
        logDetail: (String, Int?),
        tryNative: (@MainActor () async -> Bool)?
    ) {
        let position = engine.currentTime

        guard let tryNative else {
            switchTracksThroughHls(from: source, at: position, audio: audio, subtitle: subtitle)
            return
        }

        itemScope.trackSwitchTask?.cancel()
        itemScope.trackSwitchTask = Task {
            if await tryNative(), !Task.isCancelled, self.source == source {
                var updated = source

                updated.selectedAudioIndex = audio
                updated.selectedSubtitleIndex = subtitle
                state = .ready(updated)
                reporter.updateSource(updated)
                reporter.updatePosition(engine.currentTime)
                reporter.progress(isPaused: !engine.isPlaying)
                Log.info("play.tracks_switched_natively", ["itemId": media.itemId, logDetail.0: logDetail.1])
                return
            }

            guard !Task.isCancelled, self.source == source else {
                return
            }

            switchTracksThroughHls(from: source, at: position, audio: audio, subtitle: subtitle)
        }
    }

    private func switchTracksThroughHls(from source: PlaybackSource, at position: Double?, audio: Int?, subtitle: Int?) {
        Log.info("play.tracks_selected", ["audioIndex": audio, "itemId": media.itemId, "subtitleIndex": subtitle])
        reporter.updatePosition(position)

        let resume = reporter.currentPosition ?? source.media.resumePositionSeconds

        itemScope.options.allowsDirect = false
        itemScope.options.selectTracks(mediaSourceId: source.mediaSourceId, audio: audio, subtitle: subtitle)
        endReport(endedNaturally: false)
        carryPosition(resume)
        reloadSource()
    }

    private func applyNextFallback(after source: PlaybackSource) -> Bool {
        if source.playMethod != .transcode {
            itemScope.options.allowsDirect = false
        } else if itemScope.options.allowsAudioCopy {
            itemScope.options.allowsAudioCopy = false
        } else if itemScope.options.allowsVideoCopy {
            itemScope.options.allowsVideoCopy = false
        } else {
            return false
        }

        itemScope.options.selectTracks(mediaSourceId: source.mediaSourceId, audio: source.selectedAudioIndex, subtitle: source.selectedSubtitleIndex)

        return true
    }

    private func carryPosition(_ position: Double) {
        media.resumePositionSeconds = position

        if session.currentMedia?.itemId == media.itemId {
            session.currentMedia?.resumePositionSeconds = position
        }
    }

    private func reloadSource() {
        itemScope.sourceTask?.cancel()
        state = .loading
        itemScope.sourceTask = Task { await loadSource(media) }
    }

    // MARK: Loading

    private func load(_ media: CurrentMedia) {
        itemScope.cancelAllTasks()
        itemScope = ItemScope()
        creditsDismissed = false

        self.media = media
        state = .loading
        requiresSignIn = false
        nextMedia = nil
        isNearEnd = false
        isInCredits = false
        upNextCountdown = nil
        upNextCountdownProgress = nil
        skipPrompt = nil
        trickplay = nil

        if let prefetchedSource, prefetchedSource.media.itemId == media.itemId {
            self.prefetchedSource = nil
            Log.info("play.playback_source_prefetch_used", ["itemId": media.itemId, "playSessionId": prefetchedSource.playSessionId])
            sourceReady(prefetchedSource)
        } else {
            prefetchedSource = nil
            itemScope.sourceTask = Task { await loadSource(media) }
        }

        itemScope.nextTask = Task { await loadNextMedia(after: media) }
        itemScope.segmentsTask = Task { await loadSegments(media) }
    }

    private func loadSegments(_ media: CurrentMedia) async {
        do {
            let segments = try await client.mediaSegments(itemId: media.itemId)

            guard !Task.isCancelled else {
                return
            }

            itemScope.segments = segments
            Log.info("play.media_segments_ready", ["itemId": media.itemId, "segmentCount": segments.count])
        } catch {
            guard !Task.isCancelled else {
                return
            }

            Log.info("play.media_segments_unavailable", ["error": error, "itemId": media.itemId])
        }
    }

    private func loadTrickplayIfNeeded(for source: PlaybackSource) {
        guard let mediaSourceId = source.mediaSourceId, mediaSourceId != itemScope.trickplayMediaSourceId else {
            return
        }

        let itemId = source.media.itemId

        itemScope.trickplayTask?.cancel()
        trickplay = nil
        itemScope.trickplayMediaSourceId = mediaSourceId
        itemScope.trickplayTask = Task {
            do {
                let manifest = try await client.trickplayManifest(itemId: itemId, mediaSourceId: mediaSourceId)

                guard !Task.isCancelled else {
                    return
                }

                trickplay = manifest
                Log.info(
                    manifest == nil ? "play.trickplay_none" : "play.trickplay_ready",
                    ["itemId": itemId, "mediaSourceId": mediaSourceId, "thumbnailCount": manifest?.thumbnailCount, "width": manifest?.width]
                )
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                Log.info("play.trickplay_unavailable", ["error": error, "itemId": itemId, "mediaSourceId": mediaSourceId])
            }
        }
    }

    private func loadSource(_ media: CurrentMedia) async {
        Log.info("play.playback_source_lookup_started", ["itemId": media.itemId])

        do {
            let source = try await client.playbackSource(for: media, options: itemScope.options)

            guard !Task.isCancelled else {
                return
            }

            Log.info("play.playback_source_lookup_succeeded", ["itemId": media.itemId, "playSessionId": source.playSessionId])
            sourceReady(source)
        } catch {
            guard !Task.isCancelled else {
                return
            }

            Log.error("play.playback_source_lookup_failed", ["error": error, "itemId": media.itemId])
            requiresSignIn = error.isUnauthorized
            state = .failed(errorMessage(error, fallback: String(localized: "Unable to start playback.", bundle: .module)))
        }
    }

    private func loadNextMedia(after media: CurrentMedia) async {
        do {
            let next = try await client.rankedNextMedia(
                after: media,
                context: PlaybackQueueContext(
                    recentItemIds: session.queue.recentCompletedItemIds,
                    recentSeriesIds: session.queue.recentCompletedSeriesIds
                )
            )

            guard !Task.isCancelled else {
                return
            }

            nextMedia = next

            guard let next else {
                Log.info("play.next_media_empty", ["itemId": media.itemId])
                itemScope.pendingNaturalEnd = false
                return
            }

            Log.info("play.next_media_ready", ["itemId": next.itemId, "sourceItemId": media.itemId])

            if itemScope.pendingNaturalEnd {
                Log.info("play.natural_end_autoplay_next", ["itemId": next.itemId, "sourceItemId": media.itemId])
                playNext(next)
            } else {
                prefetchNextSourceIfNeeded()
            }
        } catch {
            guard !Task.isCancelled else {
                return
            }

            nextMedia = nil
            Log.error("play.next_media_lookup_failed", ["error": error, "itemId": media.itemId])
            itemScope.pendingNaturalEnd = false
        }
    }

    private func prefetchNextSourceIfNeeded() {
        guard isNearEnd, let nextMedia, itemScope.prefetchItemId != nextMedia.itemId else {
            return
        }

        itemScope.prefetchItemId = nextMedia.itemId
        itemScope.prefetchTask = Task {
            do {
                let source = try await client.playbackSource(for: nextMedia, options: PlaybackOptions())

                guard !Task.isCancelled else {
                    return
                }

                prefetchedSource = source
                Log.info("play.next_source_prefetched", ["itemId": nextMedia.itemId, "playSessionId": source.playSessionId])
            } catch {
                guard !Task.isCancelled else {
                    return
                }

                Log.info("play.next_source_prefetch_failed", ["error": error, "itemId": nextMedia.itemId])
            }
        }
    }

    private func playNext(_ next: CurrentMedia) {
        itemScope.pendingNaturalEnd = false
        endReport(endedNaturally: false)
        session.currentMedia = next
        load(next)
    }

    private func sourceReady(_ source: PlaybackSource) {
        state = .ready(source)
        loadTrickplayIfNeeded(for: source)
        reporter.start(source)
        engine.load(source)
    }

    private func endReport(endedNaturally: Bool, failed: Bool = false) {
        guard let (source, position) = reporter.stop(failed: failed) else {
            return
        }

        if !endedNaturally {
            persistLastActive(source.media, position)
        }
    }

    private func persistLastActive(_ media: CurrentMedia, _ position: Double) {
        guard position > 0, lastActiveWrittenItemId != media.itemId else {
            return
        }

        lastActiveWrittenItemId = media.itemId
        session.updateQueue { $0.lastActiveItemId = media.itemId }
    }

    private func setIfChanged<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<PlaybackModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }
}
