import Foundation
import Observation

/// Preview: rank the startup item once into `currentMedia`, and let the
/// user Shuffle away from a bad suggestion, and pick a fresh one when the app
/// returns after a while. Preview never creates a player, preflights a stream,
/// reports playstate, or persists queue context. It does warm the connection
/// measurement playback starts with, so Play does not wait for it.
@MainActor
@Observable
public final class PreviewModel {
    public let session: ActiveSession
    public private(set) var loadError: String?
    public private(set) var isShuffling = false
    /// The server no longer accepts this user's token; only signing in
    /// again helps.
    public private(set) var requiresSignIn = false
    /// The library has nothing tagged `meercast` yet; trying again only helps
    /// once the user has tagged something in Jellyfin.
    public private(set) var isLibraryEmpty = false

    /// Items and series skipped by Shuffle during this preview, so repeated
    /// presses do not bounce back to earlier suggestions.
    @ObservationIgnored private var shuffleExcludedItemIds: [String] = []
    @ObservationIgnored private var shuffleExcludedSeriesIds: [String] = []
    @ObservationIgnored private var lastLoadedAt: Date
    @ObservationIgnored private var isRefreshing = false
    private let staleAfter: TimeInterval
    /// Waits before looking again after a connection failure, which is common
    /// right after launch while the network or the server wakes up.
    private let connectionRetryDelays: [Duration]
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    public var isLoading: Bool {
        session.currentMedia == nil && loadError == nil
    }

    public init(
        session: ActiveSession,
        staleAfter: TimeInterval = 15 * 60,
        connectionRetryDelays: [Duration] = [.seconds(2), .seconds(4)],
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.session = session
        self.staleAfter = staleAfter
        self.connectionRetryDelays = connectionRetryDelays
        self.now = now
        self.sleep = sleep
        self.lastLoadedAt = now()
    }

    public func loadIfNeeded() async {
        guard session.currentMedia == nil else {
            return
        }

        let queue = session.queue

        loadError = nil
        requiresSignIn = false
        isLibraryEmpty = false
        Log.info(
            "preview.media_lookup_started",
            [
                "lastActiveItemId": queue.lastActiveItemId,
                "recentItemIdCount": queue.recentCompletedItemIds.count,
                "recentSeriesIds": queue.recentCompletedSeriesIds,
                "userId": session.user.id,
            ]
        )

        do {
            let media = try await startupMedia()

            guard !Task.isCancelled else {
                return
            }

            session.currentMedia = media
            lastLoadedAt = now()
            Log.info("preview.media_lookup_succeeded", ["itemId": media.itemId, "seriesId": media.seriesId])
            warmUpPlayback()
        } catch {
            guard !Task.isCancelled else {
                return
            }

            Log.error("preview.media_lookup_failed", ["error": error, "userId": session.user.id])
            fail(error, fallback: String(localized: "Unable to load the meercast video.", bundle: .module))
        }
    }

    /// The app returned to the foreground: try a failed lookup again, and
    /// replace a suggestion that may have gone stale (watched elsewhere, or a
    /// resume position that moved on). A failure keeps the suggestion on
    /// screen, unless the server rejected the token: then nothing can play.
    public func refreshIfStale(now currentDate: Date? = nil) async {
        let timestamp = currentDate ?? now()

        guard let current = session.currentMedia else {
            if loadError != nil {
                await loadIfNeeded()
            }

            return
        }

        guard !isShuffling, !isRefreshing, timestamp.timeIntervalSince(lastLoadedAt) >= staleAfter else {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        Log.info("preview.refresh_started", ["itemId": current.itemId])
        await session.client.discardCachedSeriesEpisodes()

        do {
            let media = try await startupMedia()

            // Shuffle may have replaced the suggestion in the meantime.
            guard !Task.isCancelled, session.currentMedia?.itemId == current.itemId else {
                return
            }

            session.currentMedia = media
            lastLoadedAt = timestamp
            loadError = nil
            shuffleExcludedItemIds = []
            shuffleExcludedSeriesIds = []
            Log.info("preview.refresh_succeeded", ["itemId": media.itemId])
            warmUpPlayback()
        } catch {
            guard !Task.isCancelled else {
                return
            }

            Log.error("preview.refresh_failed", ["error": error, "itemId": current.itemId])

            if (error as? JellyfinHTTPError)?.status == 401 {
                session.currentMedia = nil
                fail(error, fallback: String(localized: "Unable to load the meercast video.", bundle: .module))
            }
        }
    }

    /// Fire and forget: the measurement is shared and its result is only used
    /// when playback starts.
    private func warmUpPlayback() {
        let client = session.client

        Task { await client.prepareForPlayback() }
    }

    /// Playback was dismissed after the server rejected the token: show the
    /// sign-in state, as if the lookup here had been rejected.
    public func playbackRequiresSignIn() {
        Log.info("preview.playback_requires_sign_in", ["userId": session.user.id])
        session.currentMedia = nil
        fail(JellyfinHTTPError(status: 401), fallback: String(localized: "Unable to load the meercast video.", bundle: .module))
    }

    private func startupMedia() async throws -> CurrentMedia {
        let queue = session.queue
        var delays = connectionRetryDelays[...]

        while true {
            do {
                return try await session.client.startupMedia(
                    lastActiveItemId: queue.lastActiveItemId,
                    recentItemIds: queue.recentCompletedItemIds,
                    recentSeriesIds: queue.recentCompletedSeriesIds
                )
            } catch {
                guard isConnectionFailure(error), let delay = delays.popFirst() else {
                    throw error
                }

                Log.info("preview.media_lookup_retrying", ["error": error])
                try await sleep(delay)
            }
        }
    }

    /// Replaces the preview media with the ranked next candidate. When the
    /// exclusion history exhausts the library, it wraps: exclusions reset to
    /// just the current item/series and the lookup retries once.
    public func shuffle() async {
        guard !isShuffling, let current = session.currentMedia else {
            return
        }

        isShuffling = true
        loadError = nil
        defer { isShuffling = false }

        var excludedItemIds = prependUnique(current.itemId, shuffleExcludedItemIds)
        var excludedSeriesIds = current.seriesId.map { prependUnique($0, shuffleExcludedSeriesIds) } ?? shuffleExcludedSeriesIds

        Log.info(
            "preview.shuffle_pressed",
            [
                "excludedItemCount": excludedItemIds.count,
                "excludedSeriesCount": excludedSeriesIds.count,
                "itemId": current.itemId,
                "seriesId": current.seriesId,
            ]
        )

        do {
            var next = try await nextMedia(after: current, excludedItemIds, excludedSeriesIds)

            if next == nil {
                excludedItemIds = [current.itemId]
                excludedSeriesIds = current.seriesId.map { [$0] } ?? []
                Log.info("preview.shuffle_exclusions_reset", ["itemId": current.itemId, "seriesId": current.seriesId])
                next = try await nextMedia(after: current, excludedItemIds, excludedSeriesIds)
            }

            guard let next else {
                Log.info("preview.shuffle_empty", ["itemId": current.itemId, "seriesId": current.seriesId])
                loadError = String(localized: "No other meercast video found.", bundle: .module)
                return
            }

            shuffleExcludedItemIds = excludedItemIds
            shuffleExcludedSeriesIds = excludedSeriesIds
            session.currentMedia = next
            Log.info("preview.shuffle_succeeded", ["itemId": next.itemId, "seriesId": next.seriesId])
        } catch {
            Log.error("preview.shuffle_failed", ["error": error, "itemId": current.itemId])
            fail(error, fallback: String(localized: "Unable to shuffle meercast video.", bundle: .module))
        }
    }

    private func fail(_ error: any Error, fallback: String) {
        loadError = errorMessage(error, fallback: fallback)
        requiresSignIn = (error as? JellyfinHTTPError)?.status == 401
        isLibraryEmpty = error is NoTaggedMediaError
    }

    private func nextMedia(after current: CurrentMedia, _ excludedItemIds: [String], _ excludedSeriesIds: [String]) async throws -> CurrentMedia? {
        try await session.client.rankedNextMedia(
            after: current,
            context: PlaybackQueueContext(
                excludeItemIds: excludedItemIds,
                excludeSeriesIds: excludedSeriesIds,
                recentItemIds: session.queue.recentCompletedItemIds,
                recentSeriesIds: session.queue.recentCompletedSeriesIds
            )
        )
    }
}

/// Failures that arrive fast and often pass by themselves. A timeout is not
/// one: the user has already waited, so they get the error and Try Again.
private func isConnectionFailure(_ error: any Error) -> Bool {
    guard let error = error as? URLError else {
        return false
    }

    return [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet].contains(error.code)
}

private func prependUnique(_ value: String, _ values: [String]) -> [String] {
    [value] + values.filter { $0 != value }
}
