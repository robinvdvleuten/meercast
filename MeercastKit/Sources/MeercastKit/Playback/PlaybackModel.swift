import Foundation
import Observation

/// Playback orchestration, independent of the native player: resolve the
/// source for the current item, look up the ranked next item and the item's
/// skippable segments, report Jellyfin playstate, persist queue context, and
/// advance on natural end, credits, or Up Next. A player driver feeds it
/// events (with the player's position), swaps its single player's item
/// whenever `source` changes, and performs seeks for skip prompts. Playback
/// failures climb a ladder here: see `playerFailed(_:position:)`.
@MainActor
@Observable
public final class PlaybackModel {
    public enum State: Equatable, Sendable {
        case loading
        case failed(String)
        case ready(PlaybackSource)
    }

    /// A prompt to jump past an intro or recap.
    public struct SkipPrompt: Equatable, Sendable {
        public var title: String
        public var targetSeconds: Double
    }

    /// Jellyfin progress cadence; the driver sends time updates this often.
    public static let reportingInterval: Duration = .seconds(10)
    /// UI cadence for skip prompts and the Up Next countdown.
    public static let tickInterval: Duration = .seconds(1)
    static let upNextRemainingSeconds = 30.0
    /// How long Up Next counts down into the credits before advancing.
    static let creditsCountdownSeconds = 10.0
    /// An outro ending within this much of the item's end is its credits.
    /// Detected ends land within 5 s of the end or at least 15 s before it.
    static let creditsEndToleranceSeconds = 10.0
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
    public private(set) var skipPrompt: SkipPrompt?
    /// The server rejected the user's token while looking up a source; only
    /// signing in again helps, which preview offers once playback is dismissed
    /// (`PreviewModel.playbackRequiresSignIn()`). Cleared by Try Again.
    public private(set) var requiresSignIn = false
    /// Where the current source's scrub thumbnails are; `nil` while loading
    /// and when the server has none (before Jellyfin 10.9, or not generated).
    public private(set) var trickplay: TrickplayManifest?
    /// The user is picking a position the player has not seeked to yet
    /// (`scrubbingChanged`). The real position says nothing about what they
    /// want, so Up Next stops counting down and the credits do not advance.
    @ObservationIgnored private var isScrubbing = false

    public var source: PlaybackSource? {
        if case .ready(let source) = state { source } else { nil }
    }

    public var upNext: CurrentMedia? {
        isNearEnd && creditsDismissedItemId != media.itemId ? nextMedia : nil
    }

    /// How much of the Up Next countdown is left, from 1 down to 0.
    public var upNextCountdownProgress: Double? {
        upNextCountdown.map { min(1, Double($0) / (isInCredits ? Self.creditsCountdownSeconds : Self.upNextRemainingSeconds)) }
    }

    /// The playstate session being reported, keyed by its source. `nil`
    /// before start and after stop.
    @ObservationIgnored private var report: (source: PlaybackSource, position: Double)?
    /// Reports are sent in order, so a stop never overtakes its start.
    @ObservationIgnored private var reportChain: Task<Void, Never>?
    /// Natural end fired before the next lookup resolved.
    @ObservationIgnored private var pendingNaturalEndItemId: String?
    /// Up-next source resolved near the end, consumed when it starts.
    @ObservationIgnored private var prefetchedSource: PlaybackSource?
    @ObservationIgnored private var prefetchItemId: String?
    var hasPrefetchedSource: Bool { prefetchedSource != nil }
    /// The persisted `lastActive` payload only changes with the item, so
    /// repeat pauses of one item skip storage entirely.
    @ObservationIgnored private var lastActiveWrittenItemId: String?
    @ObservationIgnored private var segments: [MediaSegment] = []
    /// "Watch Credits" hides Up Next for this item; natural end still advances.
    @ObservationIgnored private var creditsDismissedItemId: String?
    /// What the current item's source is negotiated with: fallbacks and the
    /// user's track choices. Reset for every item.
    @ObservationIgnored private var options = PlaybackOptions()
    /// The player is sending video to an AirPlay receiver. The receiver
    /// fetches the stream itself, without the request headers direct sources
    /// authenticate with, so only HLS (whose URL carries its own api key) can
    /// play there. Outlives items: it applies to every source negotiated while
    /// it is set.
    @ObservationIgnored private var isExternalPlaybackActive = false
    @ObservationIgnored private var segmentsTask: Task<Void, Never>?
    /// The media source `trickplay` is loaded (or loading) for; a track
    /// switch keeps the media source, so it keeps the manifest.
    @ObservationIgnored private var trickplayMediaSourceId: String?
    @ObservationIgnored private var trickplayTask: Task<Void, Never>?
    @ObservationIgnored private var sourceTask: Task<Void, Never>?
    @ObservationIgnored private var nextTask: Task<Void, Never>?
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?

    private var client: JellyfinClient { session.client }

    public init(session: ActiveSession, media: CurrentMedia) {
        self.session = session
        self.media = media
    }

    public func start() {
        load(media)
    }

    /// Leaving playback: report stop at `position`, persist `lastActive`,
    /// and carry the position back to preview so it offers Resume.
    public func stop(at position: Double?) {
        updatePosition(position)

        if let (source, position) = report, position > 0, session.currentMedia?.itemId == source.media.itemId {
            session.currentMedia?.resumePositionSeconds = position
        }

        endReport(endedNaturally: false)
        pendingNaturalEndItemId = nil

        for task in [sourceTask, nextTask, prefetchTask, segmentsTask, trickplayTask] {
            task?.cancel()
        }
    }

    /// Up Next pressed. During the credits the item counts as finished;
    /// earlier it is an interruption that keeps `lastActive`.
    public func playUpNext(at position: Double?) {
        guard let nextMedia else {
            return
        }

        Log.info("play.up_next_pressed", ["itemId": nextMedia.itemId, "sourceItemId": media.itemId, "isInCredits": isInCredits])
        updatePosition(position)

        if isInCredits {
            finishItem()
        } else {
            playNext(nextMedia)
        }
    }

    /// Keep watching the credits: hide Up Next and stop the countdown. The
    /// natural end still autoplays the next item.
    public func watchCredits() {
        Log.info("play.watch_credits_pressed", ["itemId": media.itemId])
        creditsDismissedItemId = media.itemId
        upNextCountdown = nil
    }

    /// The player screen started or ended a scrub that has not seeked yet.
    /// While it lasts, the Up Next countdown is hidden and the credits do not
    /// advance; once it ends, the next tick counts from the real position
    /// again. The natural end still advances: nothing is left to play.
    public func scrubbingChanged(_ isScrubbing: Bool) {
        self.isScrubbing = isScrubbing

        if isScrubbing {
            setIfChanged(\.upNextCountdown, nil)
        }
    }

    // MARK: Player events

    /// Progress reporting, at `reportingInterval`.
    public func playerTimeUpdated(position: Double) {
        guard report != nil else {
            return
        }

        updatePosition(position)
        sendProgress(isPaused: false)
    }

    /// UI state, at `tickInterval`: skip prompts, the Up Next window, its
    /// countdown, and advancing once the credits countdown runs out.
    public func playerTick(position: Double, duration: Double?) {
        guard report != nil, position.isFinite else {
            return
        }

        let remaining = duration.flatMap { $0.isFinite && $0 > 0 ? max(0, $0 - position) : nil }
        // Credits are an outro that runs to the end. An outro with more of
        // the item after it is skipped like an intro, never advanced from.
        let credits = duration.flatMap { duration in
            segments.first { $0.kind == .outro && $0.endSeconds >= duration - Self.creditsEndToleranceSeconds }
        }
        let creditsStart = credits?.startSeconds
        let isInCredits = creditsStart.map { position >= $0 } ?? false
        let isNearEnd = creditsStart == nil ? (remaining.map { $0 > 0 && $0 <= Self.upNextRemainingSeconds } ?? false) : isInCredits
        let skipPrompt =
            segments
            .first { $0 != credits && position >= $0.startSeconds && position < $0.endSeconds - 1 }
            .map {
                let title =
                    switch $0.kind {
                    case .intro: String(localized: "Skip Intro", bundle: .module)
                    case .recap: String(localized: "Skip Recap", bundle: .module)
                    case .outro: String(localized: "Skip Credits", bundle: .module)
                    }

                return SkipPrompt(title: title, targetSeconds: $0.endSeconds)
            }

        setIfChanged(\.isNearEnd, isNearEnd)
        setIfChanged(\.isInCredits, isInCredits)
        setIfChanged(\.skipPrompt, skipPrompt)
        prefetchNextSourceIfNeeded()

        guard upNext != nil, !isScrubbing else {
            setIfChanged(\.upNextCountdown, nil)
            return
        }

        if isInCredits, let creditsStart {
            let secondsLeft = Int((Self.creditsCountdownSeconds - (position - creditsStart)).rounded(.up))

            guard secondsLeft > 0 else {
                Log.info("play.credits_autoplay_next", ["itemId": media.itemId])
                updatePosition(position)
                finishItem()
                return
            }

            setIfChanged(\.upNextCountdown, secondsLeft)
        } else {
            setIfChanged(\.upNextCountdown, remaining.map { Int($0.rounded(.up)) })
        }
    }

    public func playerPlayingChanged(isPlaying: Bool, position: Double) {
        guard let report else {
            return
        }

        updatePosition(position)
        sendProgress(isPaused: !isPlaying)

        if !isPlaying {
            persistLastActive(report.source.media, position)
        }
    }

    public func playerDidPlayToEnd(position: Double) {
        guard report != nil else {
            return
        }

        updatePosition(position)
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
            pendingNaturalEndItemId = completed.itemId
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
            updatePosition(position)
        }

        let resume = report?.position ?? source.media.resumePositionSeconds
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
            nextTask = Task { await loadNextMedia(after: media) }
        }
    }

    /// The player started or stopped sending video to an external receiver
    /// (AirPlay). Starting moves a direct source to HLS at the current
    /// position, and keeps later items off direct play too. Stopping leaves
    /// the current item alone; the next one negotiates normally again.
    public func externalPlaybackChanged(isActive: Bool, position: Double?) {
        guard isActive != isExternalPlaybackActive else {
            return
        }

        isExternalPlaybackActive = isActive
        Log.info("play.external_playback_changed", ["isActive": isActive, "itemId": media.itemId])

        guard isActive else {
            return
        }

        options.allowsDirect = false

        // A prefetched direct source, or one still being fetched, would not
        // play on the receiver either; the next tick fetches it again.
        if prefetchedSource?.playMethod != .transcode {
            prefetchTask?.cancel()
            prefetchedSource = nil
            prefetchItemId = nil
        }

        switch state {
        case .ready(let source) where source.playMethod != .transcode:
            restreamThroughHls(from: source, at: position, audio: source.selectedAudioIndex, subtitle: source.selectedSubtitleIndex)
        case .loading:
            // The lookup in flight may come back with a direct source.
            reloadSource()
        default:
            break
        }
    }

    public func selectAudioTrack(_ index: Int, at position: Double?) {
        guard let source, source.selectedAudioIndex != index else {
            return
        }

        switchTracks(from: source, at: position, audio: index, subtitle: source.selectedSubtitleIndex)
    }

    /// `nil` turns subtitles off.
    public func selectSubtitleTrack(_ index: Int?, at position: Double?) {
        guard let source, source.selectedSubtitleIndex != index else {
            return
        }

        switchTracks(from: source, at: position, audio: source.selectedAudioIndex, subtitle: index)
    }

    /// Selected tracks always come through HLS, which remuxes when it can:
    /// one path for every container, including the subtitles and audio tracks
    /// `AVPlayer` cannot pick from a direct source.
    private func switchTracks(from source: PlaybackSource, at position: Double?, audio: Int?, subtitle: Int?) {
        Log.info("play.tracks_selected", ["audioIndex": audio, "itemId": media.itemId, "subtitleIndex": subtitle])
        restreamThroughHls(from: source, at: position, audio: audio, subtitle: subtitle)
    }

    /// Replaces the current source with an HLS one at the current position,
    /// with the given tracks. Not a failure: the old source reports a normal
    /// stop and the new one a fresh start.
    private func restreamThroughHls(from source: PlaybackSource, at position: Double?, audio: Int?, subtitle: Int?) {
        updatePosition(position)

        let resume = report?.position ?? source.media.resumePositionSeconds

        options.allowsDirect = false
        options.audioStreamIndex = audio
        options.mediaSourceId = source.mediaSourceId
        options.subtitleStreamIndex = subtitle ?? -1
        endReport(endedNaturally: false)
        carryPosition(resume)
        reloadSource()
    }

    /// Narrows `options` to the next rung; `false` once none is left.
    private func applyNextFallback(after source: PlaybackSource) -> Bool {
        if source.playMethod != .transcode {
            options.allowsDirect = false
        } else if options.allowsAudioCopy {
            options.allowsAudioCopy = false
        } else if options.allowsVideoCopy {
            options.allowsVideoCopy = false
        } else {
            return false
        }

        // Keep the tracks that were playing through the change of source.
        options.audioStreamIndex = source.selectedAudioIndex
        options.mediaSourceId = source.mediaSourceId
        options.subtitleStreamIndex = source.selectedSubtitleIndex ?? -1

        return true
    }

    /// The next source starts here, and preview offers Resume from here.
    private func carryPosition(_ position: Double) {
        media.resumePositionSeconds = position

        if session.currentMedia?.itemId == media.itemId {
            session.currentMedia?.resumePositionSeconds = position
        }
    }

    /// What a new item negotiates with: the defaults, minus direct play while
    /// an AirPlay receiver is the destination.
    private func negotiationDefaults() -> PlaybackOptions {
        var options = PlaybackOptions()

        options.allowsDirect = !isExternalPlaybackActive

        return options
    }

    private func isUsableWhereItPlays(_ source: PlaybackSource) -> Bool {
        !isExternalPlaybackActive || source.playMethod == .transcode
    }

    private func reloadSource() {
        sourceTask?.cancel()
        state = .loading
        sourceTask = Task { await loadSource(media) }
    }

    // MARK: Loading

    private func load(_ media: CurrentMedia) {
        for task in [sourceTask, nextTask, prefetchTask, segmentsTask, trickplayTask] {
            task?.cancel()
        }

        self.media = media
        state = .loading
        requiresSignIn = false
        nextMedia = nil
        isNearEnd = false
        isInCredits = false
        upNextCountdown = nil
        skipPrompt = nil
        segments = []
        trickplay = nil
        trickplayMediaSourceId = nil
        prefetchItemId = nil
        options = negotiationDefaults()

        if let prefetchedSource, prefetchedSource.media.itemId == media.itemId, isUsableWhereItPlays(prefetchedSource) {
            self.prefetchedSource = nil
            Log.info("play.playback_source_prefetch_used", ["itemId": media.itemId, "playSessionId": prefetchedSource.playSessionId])
            sourceReady(prefetchedSource)
        } else {
            prefetchedSource = nil
            sourceTask = Task { await loadSource(media) }
        }

        nextTask = Task { await loadNextMedia(after: media) }
        segmentsTask = Task { await loadSegments(media) }
    }

    /// Best-effort: without segments there is simply no skip prompt and Up
    /// Next falls back to the final 30 seconds.
    private func loadSegments(_ media: CurrentMedia) async {
        do {
            let segments = try await client.mediaSegments(itemId: media.itemId)

            guard !Task.isCancelled else {
                return
            }

            self.segments = segments
            Log.info("play.media_segments_ready", ["itemId": media.itemId, "segmentCount": segments.count])
        } catch {
            Log.info("play.media_segments_unavailable", ["error": error, "itemId": media.itemId])
        }
    }

    /// Best-effort, once per media source: without a manifest scrubbing
    /// simply has no preview.
    private func loadTrickplayIfNeeded(for source: PlaybackSource) {
        guard let mediaSourceId = source.mediaSourceId, mediaSourceId != trickplayMediaSourceId else {
            return
        }

        let itemId = source.media.itemId

        trickplayTask?.cancel()
        trickplay = nil
        trickplayMediaSourceId = mediaSourceId
        trickplayTask = Task {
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
                // A newer source or the end of playback cancelled it; that is
                // not a failure.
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
            let source = try await client.playbackSource(for: media, options: options)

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
                clearPendingNaturalEnd(media)
                return
            }

            Log.info("play.next_media_ready", ["itemId": next.itemId, "sourceItemId": media.itemId])

            if pendingNaturalEndItemId == media.itemId {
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
            clearPendingNaturalEnd(media)
        }
    }

    /// Near the end, resolve the up-next source once (best-effort) so the
    /// swap does not wait on a PlaybackInfo round trip.
    private func prefetchNextSourceIfNeeded() {
        guard isNearEnd, let nextMedia, prefetchItemId != nextMedia.itemId else {
            return
        }

        prefetchItemId = nextMedia.itemId
        prefetchTask = Task {
            do {
                let source = try await client.playbackSource(for: nextMedia, options: negotiationDefaults())

                guard !Task.isCancelled, isUsableWhereItPlays(source) else {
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
        pendingNaturalEndItemId = nil
        // The previous session's stop is reported before the next source
        // reaches the player.
        endReport(endedNaturally: false)
        session.currentMedia = next
        load(next)
    }

    private func clearPendingNaturalEnd(_ media: CurrentMedia) {
        if pendingNaturalEndItemId == media.itemId {
            pendingNaturalEndItemId = nil
        }
    }

    private func setIfChanged<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<PlaybackModel, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    // MARK: Reporting

    private func sourceReady(_ source: PlaybackSource) {
        state = .ready(source)
        loadTrickplayIfNeeded(for: source)
        report = (source, source.media.resumePositionSeconds)
        Log.info("video.reporting_start_sent", ["itemId": source.media.itemId, "playSessionId": source.playSessionId])
        enqueueReport("video.reporting_start_failed") { client in
            try await client.reportPlaybackStarted(source, positionSeconds: source.media.resumePositionSeconds)
        }
    }

    private func updatePosition(_ position: Double?) {
        if let position, position.isFinite, report != nil {
            report?.position = position
        }
    }

    private func sendProgress(isPaused: Bool) {
        guard let (source, position) = report else {
            return
        }

        enqueueReport(isPaused ? "video.reporting_pause_failed" : "video.reporting_progress_failed") { client in
            try await client.reportPlaybackProgress(source, positionSeconds: position, isPaused: isPaused)
        }
    }

    private func endReport(endedNaturally: Bool, failed: Bool = false) {
        guard let (source, position) = report else {
            return
        }

        report = nil

        if !endedNaturally {
            persistLastActive(source.media, position)
        }

        Log.info("video.reporting_stop_sent", ["failed": failed, "itemId": source.media.itemId, "positionSeconds": position])
        enqueueReport("video.reporting_stop_failed") { client in
            try await client.reportPlaybackStopped(source, positionSeconds: position, failed: failed)
        }
    }

    /// Reporting failures are logged and never affect playback.
    private func enqueueReport(_ failureEvent: String, _ send: @escaping @Sendable (JellyfinClient) async throws -> Void) {
        let previous = reportChain
        let client = client

        reportChain = Task {
            await previous?.value

            do {
                try await send(client)
            } catch {
                Log.error(failureEvent, ["error": error])
            }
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
}
