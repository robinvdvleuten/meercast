import Foundation
import Observation

/// Playback orchestration, independent of the native player: resolve the
/// source for the current item, look up the ranked next item, report
/// Jellyfin playstate, persist queue context, and advance on natural end or
/// Up Next. A player driver feeds it events (with the player's position)
/// and swaps its single player's item whenever `source` changes.
@MainActor
@Observable
public final class PlaybackModel {
    public enum State: Equatable, Sendable {
        case loading
        case failed(String)
        case ready(PlaybackSource)
    }

    /// Jellyfin progress cadence; the driver sends time updates this often.
    public static let reportingInterval: Duration = .seconds(10)
    static let upNextRemainingSeconds = 30.0

    public let session: ActiveSession
    public private(set) var media: CurrentMedia
    public private(set) var state = State.loading
    /// The ranked item after `media`; shared by Up Next and natural-end
    /// autoplay.
    public private(set) var nextMedia: CurrentMedia?
    public private(set) var isNearEnd = false

    public var source: PlaybackSource? {
        if case .ready(let source) = state { source } else { nil }
    }

    public var upNext: CurrentMedia? {
        isNearEnd ? nextMedia : nil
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
    /// The persisted `lastActive` payload only changes with the item, so
    /// repeat pauses of one item skip storage entirely.
    @ObservationIgnored private var lastActiveWrittenItemId: String?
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

    /// Leaving playback: report stop at `position` and persist `lastActive`.
    public func stop(at position: Double?) {
        updatePosition(position)
        endReport(endedNaturally: false)
        pendingNaturalEndItemId = nil

        for task in [sourceTask, nextTask, prefetchTask] {
            task?.cancel()
        }
    }

    public func playUpNext(at position: Double?) {
        guard let nextMedia else {
            return
        }

        Log.info("play.up_next_pressed", ["itemId": nextMedia.itemId, "sourceItemId": media.itemId])
        updatePosition(position)
        playNext(nextMedia)
    }

    // MARK: Player events

    public func playerTimeUpdated(position: Double, duration: Double?) {
        let remaining = duration.flatMap { $0.isFinite && $0 > 0 ? max(0, $0 - position) : nil }
        let isNearEnd = remaining.map { $0 > 0 && $0 <= Self.upNextRemainingSeconds } ?? false

        if isNearEnd != self.isNearEnd {
            self.isNearEnd = isNearEnd
        }

        prefetchNextSourceIfNeeded()

        guard report != nil else {
            return
        }

        updatePosition(position)
        sendProgress(isPaused: false)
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

    public func playerFailed(_ message: String) {
        Log.error("play.player_failed", ["itemId": media.itemId, "message": message])
        state = .failed(message)
        endReport(endedNaturally: false, failed: true)
    }

    // MARK: Loading

    private func load(_ media: CurrentMedia) {
        for task in [sourceTask, nextTask, prefetchTask] {
            task?.cancel()
        }

        self.media = media
        state = .loading
        nextMedia = nil
        isNearEnd = false
        prefetchItemId = nil

        if let prefetchedSource, prefetchedSource.media.itemId == media.itemId {
            self.prefetchedSource = nil
            Log.info("play.playback_source_prefetch_used", ["itemId": media.itemId, "playSessionId": prefetchedSource.playSessionId])
            sourceReady(prefetchedSource)
        } else {
            prefetchedSource = nil
            sourceTask = Task { await loadSource(media) }
        }

        nextTask = Task { await loadNextMedia(after: media) }
    }

    private func loadSource(_ media: CurrentMedia) async {
        Log.info("play.playback_source_lookup_started", ["itemId": media.itemId])

        do {
            let source = try await client.playbackSource(for: media)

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
            state = .failed(errorMessage(error, fallback: "Unable to start playback."))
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
                let source = try await client.playbackSource(for: nextMedia)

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

    // MARK: Reporting

    private func sourceReady(_ source: PlaybackSource) {
        state = .ready(source)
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
