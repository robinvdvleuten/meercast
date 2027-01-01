import Foundation

let meercastTag = "meercast"
/// Top-level programmable units: one entry per tagged series (regardless of
/// episode count) and one per standalone video item.
let queueUnitItemTypes = [BaseItemKind.series, .movie, .video, .musicVideo, .trailer].map(\.rawValue)
let videoItemTypes = [BaseItemKind.movie, .episode, .video, .musicVideo, .trailer].map(\.rawValue)
let previewImageTypes = [ImageType.primary, .backdrop, .logo].map(\.rawValue)
let progressiveDirectPlayContainers = ["mp4", "m4v", "mov"]
let ticksPerSecond = 10_000_000.0
/// Random sample size for the tagged queue page: a representative slice of
/// the tagged library, well above `recentItemHistoryLimit` so soft demotion
/// always leaves fresh candidates.
private let taggedQueueSampleLimit = 100
/// Tag eligibility is filtered client-side, so a tagged resumable item past
/// this page would be missed; keep it larger than any realistic Continue
/// Watching list.
private let resumeItemsLookupLimit = 100
private let seriesEpisodesLookupLimit = 1_000

/// The metadata every item that can become `CurrentMedia` needs. Reading
/// `Tags` or `Overview` needs them in `fields`, reading `UserData` needs
/// `enableUserData`, and image tags (including an episode's inherited series
/// logo) are only returned for the `enableImageTypes` listed. A server-side
/// `tags` filter alone does not return `Tags`.
func itemDetailQuery(userId: String) -> Query {
    var query = Query()

    query.add("enableImages", true)
    query.add("enableImageTypes", previewImageTypes)
    query.add("enableUserData", true)
    query.add("fields", ["Tags", "Overview"])
    query.add("imageTypeLimit", 1)
    query.add("userId", userId)

    return query
}

/// The shared request shape for meercast playable video lists (Continue
/// Watching, single-item lookups, and the episode-only fallback).
func meercastItemQuery(userId: String) -> Query {
    var query = itemDetailQuery(userId: userId)

    query.add("includeItemTypes", videoItemTypes)
    query.add("mediaTypes", ["Video"])

    return query
}

/// The authenticated media and playback surface that models depend on.
/// `JellyfinClient` is the production implementation; tests can substitute
/// lightweight fakes without going through HTTP.
public protocol JellyfinMediaClient: Sendable {
    var userId: String { get }

    func startupMedia(lastActiveItemId: String?, recentItemIds: [String], recentSeriesIds: [String]) async throws -> CurrentMedia
    func rankedNextMedia(after current: CurrentMedia, context: PlaybackQueueContext) async throws -> CurrentMedia?
    func playbackSource(for media: CurrentMedia, options: PlaybackOptions) async throws -> PlaybackSource
    func prepareForPlayback() async
    func discardCachedSeriesEpisodes() async
    func mediaSegments(itemId: String) async throws -> [MediaSegment]
    func trickplayManifest(itemId: String, mediaSourceId: String, preferredWidth: Int) async throws -> TrickplayManifest?
    func trickplaySheet(_ sheet: TrickplaySheet) async throws -> Data
    func reportPlaybackStarted(_ source: PlaybackSource, positionSeconds: Double) async throws
    func reportPlaybackProgress(_ source: PlaybackSource, positionSeconds: Double, isPaused: Bool) async throws
    func reportPlaybackStopped(_ source: PlaybackSource, positionSeconds: Double, failed: Bool) async throws
}

extension JellyfinMediaClient {
    public func playbackSource(for media: CurrentMedia) async throws -> PlaybackSource {
        try await playbackSource(for: media, options: PlaybackOptions())
    }

    public func trickplayManifest(itemId: String, mediaSourceId: String) async throws -> TrickplayManifest? {
        try await trickplayManifest(itemId: itemId, mediaSourceId: mediaSourceId, preferredWidth: TrickplayManifest.preferredWidth)
    }

    public func reportPlaybackStopped(_ source: PlaybackSource, positionSeconds: Double) async throws {
        try await reportPlaybackStopped(source, positionSeconds: positionSeconds, failed: false)
    }
}

/// The authenticated media and playback surface, bound to one user. A new
/// session creates a new client, so per-session caches die with it.
public actor JellyfinClient: JellyfinMediaClient {
    nonisolated let api: JellyfinAPI
    public nonisolated let userId: String
    /// Series episode pages: shuffle and up-next resolution hit the same
    /// series repeatedly. Tasks are cached so concurrent callers share one
    /// request; failures are evicted so the next call retries.
    var seriesEpisodesCache: [String: Task<[JellyfinItem], any Error>] = [:]
    var bitrateMeasurement: (task: Task<Int, Never>, startedAt: ContinuousClock.Instant)?
    nonisolated let decodesHEVC: Bool
    nonisolated let monotonicNow: @Sendable () -> ContinuousClock.Instant

    public init(api: JellyfinAPI, userId: String) {
        self.init(api: api, userId: userId, decodesHEVC: deviceDecodesHEVC())
    }

    init(
        api: JellyfinAPI,
        userId: String,
        decodesHEVC: Bool,
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.api = api
        self.userId = userId
        self.decodesHEVC = decodesHEVC
        self.monotonicNow = monotonicNow
    }

    // MARK: Queue selection

    /// Startup selection: tagged Continue Watching first, then a still-valid
    /// `lastActive` hint, then the ranked queue.
    public func startupMedia(
        lastActiveItemId: String?,
        recentItemIds: [String],
        recentSeriesIds: [String]
    ) async throws -> CurrentMedia {
        if let resumeItem = try await firstResumableTaggedItem() {
            return try currentMedia(resumeItem)
        }

        // The hint lookup and the ranked queue page are independent, so fire
        // both (hint first): a stale hint costs no extra round trip before
        // the fallback. The page is only awaited on the fallback path, so an
        // accepted hint neither waits for it nor fails when it fails.
        async let lastActiveLookup = item(id: lastActiveItemId)
        let queuePage = Task { try await self.taggedQueuePage() }

        defer { queuePage.cancel() }

        if let lastActiveItem = try await lastActiveLookup,
            isPartiallyWatched(lastActiveItem),
            try await !eligibleTaggedItems([lastActiveItem]).isEmpty
        {
            Log.info("jellyfin.startup_media_last_active_selected", ["itemId": lastActiveItem.id, "userId": userId])
            return try currentMedia(lastActiveItem)
        }

        let queueItems = try await queuePage.value

        Log.info(
            "jellyfin.startup_media_ranked_fallback",
            ["recentItemIdCount": recentItemIds.count, "recentSeriesIds": recentSeriesIds, "userId": userId]
        )

        let rankedItems = rank(queueItems, context: PlaybackQueueContext(recentItemIds: recentItemIds, recentSeriesIds: recentSeriesIds))

        if let resolved = try await firstResolvedPlayableItem(from: rankedItems) {
            return try currentMedia(resolved)
        }

        throw NoTaggedMediaError()
    }

    /// The ranked candidate to play after `current`. The current item is
    /// always excluded, including from series resolution, so this can never
    /// resolve to the currently playing episode. Returns `nil` when the
    /// exclusions exhaust the tagged pool.
    public func rankedNextMedia(after current: CurrentMedia, context: PlaybackQueueContext) async throws -> CurrentMedia? {
        let excludeItemIds = [current.itemId] + context.excludeItemIds
        let rankedItems = rank(
            try await taggedQueuePage(),
            context: PlaybackQueueContext(
                excludeItemIds: excludeItemIds,
                excludeSeriesIds: context.excludeSeriesIds,
                recentItemIds: pushRecentItem(context.recentItemIds, current.itemId),
                recentSeriesIds: pushRecentSeries(context.recentSeriesIds, current.seriesId)
            )
        )

        guard let resolved = try await firstResolvedPlayableItem(from: rankedItems, excluding: excludeItemIds) else {
            return nil
        }

        return try currentMedia(resolved)
    }

    /// Forgets every cached series page, for when watch state may have changed
    /// elsewhere (another device, while the app was in the background).
    public func discardCachedSeriesEpisodes() {
        seriesEpisodesCache = [:]
    }

    // MARK: Item requests

    /// Fetches tagged programmable units (`Series`, `Movie`, `Video`,
    /// `MusicVideo`, `Trailer`) so a 200-episode series gets the same weight as
    /// a movie and sequence-tag groups see all participating shows. Falls back
    /// to directly tagged episodes when no top-level unit is tagged.
    private func taggedQueuePage() async throws -> [JellyfinItem] {
        var unitQuery = itemDetailQuery(userId: userId)

        unitQuery.add("includeItemTypes", queueUnitItemTypes)
        unitQuery.add("limit", taggedQueueSampleLimit)
        unitQuery.add("recursive", true)
        unitQuery.add("sortBy", ["Random"])
        unitQuery.add("tags", [meercastTag])

        let units: ItemsResult = try await api.get("/Items", query: unitQuery.items)

        if let items = units.items, !items.isEmpty {
            return items
        }

        var episodeQuery = itemDetailQuery(userId: userId)

        episodeQuery.add("includeItemTypes", [BaseItemKind.episode.rawValue])
        episodeQuery.add("limit", taggedQueueSampleLimit)
        episodeQuery.add("mediaTypes", ["Video"])
        episodeQuery.add("recursive", true)
        episodeQuery.add("sortBy", ["Random"])
        episodeQuery.add("tags", [meercastTag])

        let episodes: ItemsResult = try await api.get("/Items", query: episodeQuery.items)

        return episodes.items ?? []
    }

    private func item(id: String?) async throws -> JellyfinItem? {
        guard let id else {
            return nil
        }

        var query = meercastItemQuery(userId: userId)

        query.add("ids", [id])
        query.add("limit", 1)
        query.add("recursive", true)

        let result: ItemsResult = try await api.get("/Items", query: query.items)

        return result.items?.first { $0.id != nil }
    }

    private func firstResumableTaggedItem() async throws -> JellyfinItem? {
        var query = meercastItemQuery(userId: userId)

        query.add("limit", resumeItemsLookupLimit)

        let result: ItemsResult = try await api.get("/UserItems/Resume", query: query.items)
        let resumeItems = result.items ?? []
        let resumableItems = resumeItems.filter { $0.id != nil && isPartiallyWatched($0) }

        if let first = resumableItems.first, hasMeercastTag(first) {
            Log.info("jellyfin.resume_tagged_item_selected", ["itemId": first.id, "userId": userId])
            return first
        }

        if let item = try await eligibleTaggedItems(resumableItems).first {
            Log.info(
                hasMeercastTag(item) ? "jellyfin.resume_tagged_item_selected" : "jellyfin.resume_series_tagged_item_selected",
                ["itemId": item.id, "userId": userId]
            )
            return item
        }

        Log.info(
            resumableItems.isEmpty ? "jellyfin.resume_tagged_item_empty" : "jellyfin.resume_tagged_item_no_match",
            ["resumableItemCount": resumableItems.count, "resumeItemCount": resumeItems.count, "userId": userId]
        )
        return nil
    }

    /// Startup eligibility: an item qualifies when it is tagged itself or
    /// when its series is tagged. Untagged items' series are batch-checked
    /// in one tagged-series request. This is not general tag inheritance;
    /// ranking and browsing only see directly tagged items.
    private func eligibleTaggedItems(_ items: [JellyfinItem]) async throws -> [JellyfinItem] {
        guard !items.isEmpty else {
            return []
        }

        let seriesIds = orderedUnique(items.filter { !hasMeercastTag($0) }.compactMap(\.seriesId))
        var taggedSeriesIds = Set<String>()

        if !seriesIds.isEmpty {
            var query = Query()

            query.add("fields", ["Tags"])
            query.add("ids", seriesIds)
            query.add("includeItemTypes", [BaseItemKind.series.rawValue])
            query.add("limit", seriesIds.count)
            query.add("tags", [meercastTag])
            query.add("userId", userId)

            let result: ItemsResult = try await api.get("/Items", query: query.items)

            taggedSeriesIds = Set((result.items ?? []).compactMap(\.id))
        }

        return items.filter { hasMeercastTag($0) || $0.seriesId.map(taggedSeriesIds.contains) == true }
    }

    private func seriesEpisodes(_ seriesId: String) async throws -> [JellyfinItem] {
        if let cached = seriesEpisodesCache[seriesId] {
            return try await cached.value
        }

        let api = api
        let userId = userId
        let request = Task {
            var query = itemDetailQuery(userId: userId)

            query.add("limit", seriesEpisodesLookupLimit)

            let result: ItemsResult = try await api.get("/Shows/\(seriesId)/Episodes", query: query.items)

            return (result.items ?? []).filter { $0.seriesId == seriesId }
        }

        seriesEpisodesCache[seriesId] = request

        do {
            return try await request.value
        } catch {
            if seriesEpisodesCache[seriesId] == request {
                seriesEpisodesCache[seriesId] = nil
            }

            throw error
        }
    }

    /// Playback changes a series' watch state, so its cached page is stale
    /// once playback starts or stops.
    func invalidateSeriesEpisodes(_ seriesId: String?) {
        if let seriesId {
            seriesEpisodesCache[seriesId] = nil
        }
    }

    // MARK: Series resolution

    /// Walks ranked candidates until one resolves to a playable item, skipping
    /// any series whose episodes are empty or all excluded.
    private func firstResolvedPlayableItem(from rankedItems: [JellyfinItem], excluding excludeItemIds: [String] = []) async throws -> JellyfinItem? {
        var exhaustedSeriesIds = Set<String>()

        for item in rankedItems {
            let seriesId = candidateSeriesId(item)

            if let seriesId, exhaustedSeriesIds.contains(seriesId) {
                continue
            }

            if let resolved = try await resolveSeriesPlayableItem(item, excluding: excludeItemIds) {
                return resolved
            }

            if let seriesId {
                exhaustedSeriesIds.insert(seriesId)
            }
        }

        return nil
    }

    /// Resolves a ranked series (or episode of a series) to the episode that
    /// should play: a partially watched episode, else the first unplayed
    /// episode after the furthest progress, else the ranker's pick of a fully
    /// watched series. Excluded ids are dropped from the series page first;
    /// returns `nil` when that leaves nothing.
    private func resolveSeriesPlayableItem(_ item: JellyfinItem, excluding excludeItemIds: [String] = []) async throws -> JellyfinItem? {
        guard let itemId = item.id else {
            return nil
        }

        let isSeriesUnit = item.type == BaseItemKind.series.rawValue

        guard let seriesId = isSeriesUnit ? itemId : item.seriesId else {
            return item
        }

        let seriesPage = try await seriesEpisodes(seriesId)

        if !isSeriesUnit, !seriesPage.contains(where: { $0.id == itemId }) {
            return item
        }

        let excluded = Set(excludeItemIds)
        let seriesItems = seriesPage.filter { $0.id.map(excluded.contains) != true }

        guard !seriesItems.isEmpty else {
            return nil
        }

        let ranked = rank(seriesItems)

        if let partial = ranked.first(where: isPartiallyWatched) {
            return partial
        }

        let ordered = seriesItems.sorted(by: isBeforeInSeries)
        let afterProgress = ordered.lastIndex(where: hasPlaybackProgress).map { ordered.index(after: $0) } ?? 0

        if let next = ordered[afterProgress...].first(where: { !hasPlaybackProgress($0) }) {
            return next
        }

        return ranked.first ?? seriesItems[0]
    }
}
