import Foundation
import Observation

/// Playback orchestration, independent of AVFoundation: resolve the source for
/// the current item, look up the ranked next item and skippable segments,
/// delegate playstate reporting to `PlaystateReporter`, evaluate timeline
/// prompts through `PlaybackTimeline`, persist queue context, and drive a
/// `PlayerEngine`.
@MainActor
@Observable
public final class PlaybackModel {
    public enum State: Equatable, Sendable {
        case loading
        case failed(String)
        case ready(PlaybackSource)
    }

    public typealias SkipPrompt = PlaybackTimeline.SkipPrompt

    /// Jellyfin progress cadence; the engine sends time updates this often.
    public static let reportingInterval: Duration = .seconds(10)
    /// UI cadence for skip prompts and the Up Next countdown.
    public static let tickInterval: Duration = .seconds(1)
    /// This much playback proves a source's format works, so its failure is
    /// treated as a lost connection, not an unplayable file.
    static let provenPlaybackSeconds = 10.0

    public let session: ActiveSession
    public private(set) var media: CurrentMedia
    public private(set) var state = State.loading
    /// The ranked item after `media`; shared by Up Next and natural-end
    /// autoplay.
    public private(set) var nextMedia: CurrentMedia?
    /// The Up Next window: the credits when an outro segment runs to the
    /// item's end, otherwise its final 30 seconds.
    public private(set) var isNearEnd = false
    /// The Up Next window opened because the credits started.
    public private(set) var isInCredits = false
    /// Whole seconds until the next item starts on its own; `nil` while
    /// nothing is counting down.
    public private(set) var upNextCountdown: Int?
    /// How much of the Up Next countdown is left, from 1 down to 0.
    public private(set) var upNextCountdownProgress: Double?
    public private(set) var skipPrompt: SkipPrompt?
    /// The server rejected the user's token while looking up a source; only
    /// signing in again helps, which preview offers once playback is dismissed
    /// (`PreviewModel.playbackRequiresSignIn()`). Cleared by Try Again.
    public private(set) var requiresSignIn = false
    /// Where the current source's scrub thumbnails are; `nil` while loading
    /// and when the server has none (before Jellyfin 10.9, or not generated).
    public private(set) var trickplay: TrickplayManifest?

    /// All per-item mutable bookkeeping grouped in one struct so switching
    /// items resets everything cleanly in a single replacement.
    private struct ItemScope {
        var segments: [MediaSegment] = []
        var creditsDismissed = false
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

    @ObservationIgnored private var itemScope = ItemScope()
    @ObservationIgnored private let reporter: PlaystateReporter
    @ObservationIgnored private var engine: (any PlayerEngine)?
    @ObservationIgnored private var isScrubbing = false
    /// Up-next source resolved near the end, consumed when it starts.
    @ObservationIgnored private var prefetchedSource: PlaybackSource?
    var hasPrefetchedSource: Bool { prefetchedSource != nil }
    /// The persisted `lastActive` payload only changes with the item, so
    /// repeat pauses of one item skip storage entirely.
    @ObservationIgnored private var lastActiveWrittenItemId: String?

    public var source: PlaybackSource? {
        if case .ready(let source) = state { source } else { nil }
    }

    public var upNext: CurrentMedia? {
        isNearEnd && !itemScope.creditsDismissed ? nextMedia : nil
    }

    private var client: any JellyfinMediaClient { session.client }

    public init(session: ActiveSession, media: CurrentMedia, engine: (any PlayerEngine)? = nil) {
        self.session = session
        self.media = media
        self.engine = engine
        self.reporter = PlaystateReporter(client: session.client)
        engine?.onEvent = { [weak self] event in
            self?.handleEngineEvent(event)
        }
    }

    public func start() {
        load(media)
    }

    /// Leaving playback: report stop at `position`, persist `lastActive`,
    /// carry the position back to preview so it offers Resume, and stop the
    /// engine.
    public func stop(at position: Double? = nil) {
        let resolvedPosition = position ?? engine?.currentTime

        reporter.updatePosition(resolvedPosition)

        if let activeSource = reporter.activeSource,
            let stoppedPosition = reporter.currentPosition,
            stoppedPosition > 0,
            session.currentMedia?.itemId == activeSource.media.itemId
        {
            session.currentMedia?.resumePositionSeconds = stoppedPosition
        }

        endReport(endedNaturally: false)
        itemScope.cancelAllTasks()
        engine?.stop()
    }

    /// Up Next pressed. During the credits the item counts as finished;
    /// earlier it is an interruption that keeps `lastActive`.
    public func playUpNext(at position: Double? = nil) {
        guard let nextMedia else {
            return
        }

        Log.info("play.up_next_pressed", ["itemId": nextMedia.itemId, "sourceItemId": media.itemId, "isInCredits": isInCredits])
        reporter.updatePosition(position ?? engine?.currentTime)

        if isInCredits {
            finishItem()
        } else {
            playNext(nextMedia)
        }
    }

    /// Skips past the currently active intro, recap, or non-terminal credits
    /// segment.
    public func skipActiveSegment() {
        guard let target = skipPrompt?.targetSeconds else {
            return
        }

        Log.info("video.skip_segment", ["targetSeconds": target])
        engine?.seek(to: target)
    }

    /// Keep watching the credits: hide Up Next and stop the countdown. The
    /// natural end still autoplays the next item.
    public func watchCredits() {
        Log.info("play.watch_credits_pressed", ["itemId": media.itemId])
        itemScope.creditsDismissed = true
        upNextCountdown = nil
        upNextCountdownProgress = nil
    }

    /// The player screen started or ended a scrub that has not seeked yet.
    /// While it lasts, the Up Next countdown is hidden and the credits do not
    /// advance; once it ends, the next tick counts from the real position
    /// again. The natural end still advances: nothing is left to play.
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

    /// Progress reporting, at `reportingInterval`.
    public func playerTimeUpdated(position: Double) {
        guard reporter.isActive else {
            return
        }

        reporter.updatePosition(position)
        reporter.progress(isPaused: false)
    }

    /// UI state, at `tickInterval`: skip prompts, the Up Next window, its
    /// countdown, and advancing once the credits countdown runs out.
    public func playerTick(position: Double, duration: Double?) {
        guard reporter.isActive, position.isFinite else {
            return
        }

        let snapshot = PlaybackTimeline.evaluate(
            position: position,
            duration: duration,
            segments: itemScope.segments,
            hasNextMedia: nextMedia != nil,
            isCreditsDismissed: itemScope.creditsDismissed,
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

    public func playerPlayingChanged(isPlaying: Bool, position: Double) {
        guard let activeSource = reporter.activeSource else {
            return
        }

        reporter.updatePosition(position)
        reporter.progress(isPaused: !isPlaying)

        if !isPlaying {
            persistLastActive(activeSource.media, position)
        }
    }

    public func playerDidPlayToEnd(position: Double) {
        guard reporter.isActive else {
            return
        }

        reporter.updatePosition(position)
        finishItem()
    }

    /// The item counts as watched (natural end, or skipping the credits):
    /// update the queue history and advance to the next item.
    private func finishItem() {
        endReport(endedNaturally: true)

        let completed = media

        Log.info("play.natural_end_queue_update", ["itemId": completed.itemId, "seriesId": completed.seriesId])
        // A rewatch after a natural end must persist lastActive again.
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

    /// The player gave up on the current source. Picks up from where it
    /// stopped, in this order: a source that had been playing is requested
    /// again (the connection dropped). Otherwise the file is the likely cause,
    /// so a direct source falls back to HLS, then HLS stops copying audio
    /// (cheap for the server), then video too. Only when that fails as well
    /// does the user see `message`, with `retry()` as the way forward.
    public func playerFailed(_ message: String, position: Double?) {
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

    /// Try Again after a failure, from where playback stopped.
    public func retry() {
        guard case .failed = state else {
            return
        }

        Log.info("play.retry_pressed", ["itemId": media.itemId])
        requiresSignIn = false
        reloadSource()

        if nextMedia == nil {
            itemScope.nextTask = Task { await loadNextMedia(after: media) }
        }
    }

    // MARK: Track selection

    public func selectAudioTrack(_ index: Int, at position: Double? = nil) {
        guard let source, source.selectedAudioIndex != index else {
            return
        }

        let resolvedPosition = position ?? engine?.currentTime

        if source.playMethod == .directPlay,
            let engine,
            let track = source.audioTracks.first(where: { $0.index == index })
        {
            itemScope.trackSwitchTask?.cancel()
            itemScope.trackSwitchTask = Task {
                if await engine.selectNativeAudioTrack(track), !Task.isCancelled, self.source == source {
                    var updated = source

                    updated.selectedAudioIndex = index
                    state = .ready(updated)
                    reporter.updateSource(updated)
                    reporter.updatePosition(resolvedPosition ?? engine.currentTime)
                    reporter.progress(isPaused: !engine.isPlaying)
                    Log.info("play.tracks_switched_natively", ["audioIndex": index, "itemId": media.itemId])
                    return
                }

                guard !Task.isCancelled, self.source == source else {
                    return
                }

                switchTracksThroughHls(from: source, at: resolvedPosition, audio: index, subtitle: source.selectedSubtitleIndex)
            }
            return
        }

        switchTracksThroughHls(from: source, at: resolvedPosition, audio: index, subtitle: source.selectedSubtitleIndex)
    }

    /// `nil` turns subtitles off.
    public func selectSubtitleTrack(_ index: Int?, at position: Double? = nil) {
        guard let source, source.selectedSubtitleIndex != index else {
            return
        }

        let resolvedPosition = position ?? engine?.currentTime
        let track = index.flatMap { id in source.subtitleTracks.first { $0.index == id } }
        let canTryNative = source.playMethod == .directPlay && (track == nil || (track?.isExternal == false && track?.isText == true))

        if canTryNative, let engine {
            itemScope.trackSwitchTask?.cancel()
            itemScope.trackSwitchTask = Task {
                if await engine.selectNativeSubtitleTrack(track), !Task.isCancelled, self.source == source {
                    var updated = source

                    updated.selectedSubtitleIndex = index
                    state = .ready(updated)
                    reporter.updateSource(updated)
                    reporter.updatePosition(resolvedPosition ?? engine.currentTime)
                    reporter.progress(isPaused: !engine.isPlaying)
                    Log.info("play.tracks_switched_natively", ["itemId": media.itemId, "subtitleIndex": index])
                    return
                }

                guard !Task.isCancelled, self.source == source else {
                    return
                }

                switchTracksThroughHls(from: source, at: resolvedPosition, audio: source.selectedAudioIndex, subtitle: index)
            }
            return
        }

        switchTracksThroughHls(from: source, at: resolvedPosition, audio: source.selectedAudioIndex, subtitle: index)
    }

    /// Replaces the current source with an HLS one at the current position,
    /// with the given tracks. Not a failure: the old source reports a normal
    /// stop and the new one a fresh start.
    private func switchTracksThroughHls(from source: PlaybackSource, at position: Double?, audio: Int?, subtitle: Int?) {
        Log.info("play.tracks_selected", ["audioIndex": audio, "itemId": media.itemId, "subtitleIndex": subtitle])
        reporter.updatePosition(position)

        let resume = reporter.currentPosition ?? source.media.resumePositionSeconds

        itemScope.options.allowsDirect = false
        itemScope.options.audioStreamIndex = audio
        itemScope.options.mediaSourceId = source.mediaSourceId
        itemScope.options.subtitleStreamIndex = subtitle ?? -1
        endReport(endedNaturally: false)
        carryPosition(resume)
        reloadSource()
    }

    /// Narrows `itemScope.options` to the next rung; `false` once none is left.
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

        // Keep the tracks that were playing through the change of source.
        itemScope.options.audioStreamIndex = source.selectedAudioIndex
        itemScope.options.mediaSourceId = source.mediaSourceId
        itemScope.options.subtitleStreamIndex = source.selectedSubtitleIndex ?? -1

        return true
    }

    /// The next source starts here, and preview offers Resume from here.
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

    /// Best-effort: without segments there is simply no skip prompt and Up
    /// Next falls back to the final 30 seconds.
    private func loadSegments(_ media: CurrentMedia) async {
        do {
            let segments = try await client.mediaSegments(itemId: media.itemId)

            guard !Task.isCancelled else {
                return
            }

            itemScope.segments = segments
            Log.info("play.media_segments_ready", ["itemId": media.itemId, "segmentCount": segments.count])
        } catch {
            Log.info("play.media_segments_unavailable", ["error": error, "itemId": media.itemId])
        }
    }

    /// Best-effort, once per media source: without a manifest scrubbing
    /// simply has no preview.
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
            requiresSignIn = (error as? JellyfinHTTPError)?.status == 401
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

    /// Near the end, resolve the up-next source once (best-effort) so the
    /// swap does not wait on a PlaybackInfo round trip.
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
                Log.info("play.next_source_prefetch_failed", ["error": error, "itemId": nextMedia.itemId])
            }
        }
    }

    private func playNext(_ next: CurrentMedia) {
        itemScope.pendingNaturalEnd = false
        // The previous session's stop is reported before the next source
        // reaches the player.
        endReport(endedNaturally: false)
        session.currentMedia = next
        load(next)
    }

    private func sourceReady(_ source: PlaybackSource) {
        state = .ready(source)
        loadTrickplayIfNeeded(for: source)
        reporter.start(source)
        engine?.load(source)
    }

    private func endReport(endedNaturally: Bool, failed: Bool = false) {
        guard let (source, position) = reporter.stop(failed: failed) else {
            return
        }

        if !endedNaturally {
            persistLastActive(source.media, position)
        }
    }

    /// Only partially watched playback sets `lastActive`.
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
