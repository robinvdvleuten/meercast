import Foundation

let meercastTag = "meercast"
let queueUnitItemTypes = [BaseItemKind.series, .movie, .video, .musicVideo, .trailer].map(\.rawValue)
let videoItemTypes = [BaseItemKind.movie, .episode, .video, .musicVideo, .trailer].map(\.rawValue)
let previewImageTypes = [ImageType.primary, .backdrop, .logo].map(\.rawValue)
let ticksPerSecond = 10_000_000.0
private let taggedQueueSampleLimit = 100
private let resumeItemsLookupLimit = 100
private let seriesEpisodesLookupLimit = 1_000

/// Jellyfin only returns `Tags`, `Overview`, `UserData`, and image tags
/// (including inherited series logos) when explicitly requested; filtering by
/// `tags=meercast` alone does not populate `Tags`.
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

func meercastItemQuery(userId: String) -> Query {
    var query = itemDetailQuery(userId: userId)

    query.add("includeItemTypes", videoItemTypes)
    query.add("mediaTypes", ["Video"])

    return query
}

public actor JellyfinClient: PlaystateReporting {
    nonisolated let api: JellyfinAPI
    public nonisolated let userId: String
    private var seriesEpisodesCache: [String: Task<[JellyfinItem], any Error>] = [:]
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

    public func startupMedia(
        lastActiveItemId: String?,
        recentItemIds: [String],
        recentSeriesIds: [String]
    ) async throws -> CurrentMedia {
        if let resumeItem = try await firstResumableTaggedItem() {
            return try currentMedia(resumeItem)
        }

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

    public func discardCachedSeriesEpisodes() {
        seriesEpisodesCache = [:]
    }

    // MARK: Item requests

    private func taggedQueuePage() async throws -> [JellyfinItem] {
        let units: ItemsResult = try await api.get("/Items", query: taggedQueueQuery(itemTypes: queueUnitItemTypes))

        if let items = units.items, !items.isEmpty {
            return items
        }

        let episodes: ItemsResult = try await api.get(
            "/Items",
            query: taggedQueueQuery(itemTypes: [BaseItemKind.episode.rawValue], mediaTypes: ["Video"])
        )

        return episodes.items ?? []
    }

    private func taggedQueueQuery(itemTypes: [String], mediaTypes: [String] = []) -> [URLQueryItem] {
        var query = itemDetailQuery(userId: userId)

        query.add("includeItemTypes", itemTypes)
        query.add("limit", taggedQueueSampleLimit)
        query.add("mediaTypes", mediaTypes)
        query.add("recursive", true)
        query.add("sortBy", ["Random"])
        query.add("tags", [meercastTag])

        return query.items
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

    func invalidateSeriesEpisodes(_ seriesId: String?) {
        if let seriesId {
            seriesEpisodesCache[seriesId] = nil
        }
    }

    // MARK: Series resolution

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
        let isEligible: (JellyfinItem) -> Bool = { $0.id.map(excluded.contains) != true }
        let eligibleItems = seriesPage.filter(isEligible)

        guard !eligibleItems.isEmpty else {
            return nil
        }

        let ranked = rank(eligibleItems)

        if let partial = ranked.first(where: isPartiallyWatched) {
            return partial
        }

        // Compute progress on the full series page so excluding the current
        // episode advances forward rather than jumping back to earlier unwatched episodes.
        let ordered = seriesPage.sorted(by: isBeforeInSeries)
        let afterProgress = ordered.lastIndex(where: hasPlaybackProgress).map { ordered.index(after: $0) } ?? 0

        if let next = ordered[afterProgress...].first(where: { !hasPlaybackProgress($0) && isEligible($0) }) {
            return next
        }

        return ranked.first ?? eligibleItems[0]
    }
}
