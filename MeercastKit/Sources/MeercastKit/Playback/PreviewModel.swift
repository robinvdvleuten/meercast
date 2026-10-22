import Foundation
import Observation

/// Preview: rank the startup item once into `currentMedia`, and let the
/// user Shuffle away from a bad suggestion. Preview never creates a player,
/// preflights a stream, reports playstate, or persists queue context.
@MainActor
@Observable
public final class PreviewModel {
    public let session: ActiveSession
    public private(set) var loadError: String?
    public private(set) var isShuffling = false
    /// The server no longer accepts this user's token; only signing in
    /// again helps.
    public private(set) var requiresSignIn = false

    /// Items and series skipped by Shuffle during this preview, so repeated
    /// presses do not bounce back to earlier suggestions.
    @ObservationIgnored private var shuffleExcludedItemIds: [String] = []
    @ObservationIgnored private var shuffleExcludedSeriesIds: [String] = []

    public var isLoading: Bool {
        session.currentMedia == nil && loadError == nil
    }

    public init(session: ActiveSession) {
        self.session = session
    }

    public func loadIfNeeded() async {
        guard session.currentMedia == nil else {
            return
        }

        let queue = session.queue

        loadError = nil
        requiresSignIn = false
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
            let media = try await session.client.startupMedia(
                lastActiveItemId: queue.lastActiveItemId,
                recentItemIds: queue.recentCompletedItemIds,
                recentSeriesIds: queue.recentCompletedSeriesIds
            )

            guard !Task.isCancelled else {
                return
            }

            session.currentMedia = media
            Log.info("preview.media_lookup_succeeded", ["itemId": media.itemId, "seriesId": media.seriesId])
        } catch {
            guard !Task.isCancelled else {
                return
            }

            Log.error("preview.media_lookup_failed", ["error": error, "userId": session.user.id])
            fail(error, fallback: "Unable to load the meercast video.")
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
                loadError = "No other meercast video found."
                return
            }

            shuffleExcludedItemIds = excludedItemIds
            shuffleExcludedSeriesIds = excludedSeriesIds
            session.currentMedia = next
            Log.info("preview.shuffle_succeeded", ["itemId": next.itemId, "seriesId": next.seriesId])
        } catch {
            Log.error("preview.shuffle_failed", ["error": error, "itemId": current.itemId])
            fail(error, fallback: "Unable to shuffle meercast video.")
        }
    }

    private func fail(_ error: any Error, fallback: String) {
        loadError = errorMessage(error, fallback: fallback)
        requiresSignIn = (error as? JellyfinHTTPError)?.status == 401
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

private func prependUnique(_ value: String, _ values: [String]) -> [String] {
    [value] + values.filter { $0 != value }
}
