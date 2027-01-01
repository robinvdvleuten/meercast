import Foundation

public let recentSeriesHistoryLimit = 5
/// Items churn once per playback (unlike series, of which only a few are
/// active at once), so the item window is deeper. It stays well below the
/// ranked queue sample size so soft demotion always leaves fresh candidates.
public let recentItemHistoryLimit = 25

/// Prepends `id` to a most-recent-first history, de-duplicating and capping
/// at `limit`.
public func pushRecent(_ history: [String], _ id: String?, limit: Int) -> [String] {
    guard let id else {
        return Array(history.prefix(limit))
    }

    return Array(([id] + history.filter { $0 != id }).prefix(limit))
}

public func pushRecentSeries(_ history: [String], _ seriesId: String?) -> [String] {
    pushRecent(history, seriesId, limit: recentSeriesHistoryLimit)
}

public func pushRecentItem(_ history: [String], _ itemId: String?) -> [String] {
    pushRecent(history, itemId, limit: recentItemHistoryLimit)
}

public struct PlaybackCandidate: Equatable, Sendable {
    public var id: String
    public var airDate: String?
    public var episodeIndex: Int?
    public var lastPlayedDate: String?
    public var playbackPositionTicks: Int64?
    /// Jellyfin `UserData.Played`; a played item never counts as resumable.
    public var played: Bool?
    public var seasonIndex: Int?
    public var seriesId: String?
    public var sequenceTags: [String]

    public init(
        id: String,
        airDate: String? = nil,
        episodeIndex: Int? = nil,
        lastPlayedDate: String? = nil,
        playbackPositionTicks: Int64? = nil,
        played: Bool? = nil,
        seasonIndex: Int? = nil,
        seriesId: String? = nil,
        sequenceTags: [String] = []
    ) {
        self.id = id
        self.airDate = airDate
        self.episodeIndex = episodeIndex
        self.lastPlayedDate = lastPlayedDate
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.seasonIndex = seasonIndex
        self.seriesId = seriesId
        self.sequenceTags = sequenceTags
    }
}

/// Every queue signal in one place.
public struct PlaybackQueueContext: Equatable, Sendable {
    /// Hard-excluded item ids: never ranked, never returned.
    public var excludeItemIds: [String]
    /// Hard-excluded series ids: no candidate of that series is ranked.
    public var excludeSeriesIds: [String]
    /// Recently completed item ids, most-recent-first: soft demotion only.
    public var recentItemIds: [String]
    /// Recently completed series ids, most-recent-first: soft demotion only.
    public var recentSeriesIds: [String]

    public init(
        excludeItemIds: [String] = [],
        excludeSeriesIds: [String] = [],
        recentItemIds: [String] = [],
        recentSeriesIds: [String] = []
    ) {
        self.excludeItemIds = excludeItemIds
        self.excludeSeriesIds = excludeSeriesIds
        self.recentItemIds = recentItemIds
        self.recentSeriesIds = recentSeriesIds
    }
}

// MARK: - Typed rank keys

/// Ascending optional ordering where missing values sort last.
public struct OptionalLast<Value: Comparable & Sendable>: Comparable, Sendable {
    public var value: Value?

    public init(_ value: Value?) {
        self.value = value
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        switch (lhs.value, rhs.value) {
        case (let left?, let right?): left < right
        case (.some, .none): true
        case (.none, .some), (.none, .none): false
        }
    }
}

/// Resumable items always sort ahead of non-resumable ones.
public enum ResumeRank: Comparable, Sendable {
    case resumable
    case notResumable
}

/// Soft recency demotion: absent ids sort first, most-recent sorts last.
public enum RecencyRank: Comparable, Sendable {
    case notRecent
    /// Larger values mean more recently played, so they sort later.
    case recent(Int)
}

/// Continuation within a sequence unit: the most recently watched series
/// sorts first, non-continuing series sort last.
public enum ContinuationRank: Comparable, Sendable {
    case continuing(Int)
    case none
}

/// Never-played items sort before played items, then least-recently-played first.
public enum PlayHistoryRank: Comparable, Sendable {
    case neverPlayed
    case played(Date)
}

/// Canonical ordering of episodes inside a series.
public struct EpisodeOrderKey: Comparable, Sendable {
    public var season: OptionalLast<Int>
    public var episode: OptionalLast<Int>
    public var airDate: OptionalLast<Date>

    public init(season: Int?, episode: Int?, airDate: Date?) {
        self.season = OptionalLast(season)
        self.episode = OptionalLast(episode)
        self.airDate = OptionalLast(airDate)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.season, lhs.episode, lhs.airDate) < (rhs.season, rhs.episode, rhs.airDate)
    }
}

/// Orders members inside one sequence unit; the minimum member is the unit head.
public struct WithinUnitRankKey: Comparable, Sendable {
    public var playHistory: PlayHistoryRank
    public var continuation: ContinuationRank
    public var sequenceSeries: Int
    public var episodeOrder: EpisodeOrderKey
    public var originalIndex: Int

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.playHistory, lhs.continuation, lhs.sequenceSeries, lhs.episodeOrder, lhs.originalIndex)
            < (rhs.playHistory, rhs.continuation, rhs.sequenceSeries, rhs.episodeOrder, rhs.originalIndex)
    }
}

/// Orders units against each other by their head's properties.
public struct UnitHeadRankKey: Comparable, Sendable {
    public var recentItem: RecencyRank
    public var recentSeries: RecencyRank
    public var playHistory: PlayHistoryRank
    public var sequenceGroup: Int
    public var sequenceSeries: Int
    public var episodeOrder: EpisodeOrderKey
    public var originalIndex: Int

    public static func < (lhs: Self, rhs: Self) -> Bool {
        if (lhs.recentItem, lhs.recentSeries, lhs.playHistory) != (rhs.recentItem, rhs.recentSeries, rhs.playHistory) {
            return (lhs.recentItem, lhs.recentSeries, lhs.playHistory) < (rhs.recentItem, rhs.recentSeries, rhs.playHistory)
        }

        return (lhs.sequenceGroup, lhs.sequenceSeries, lhs.episodeOrder, lhs.originalIndex)
            < (rhs.sequenceGroup, rhs.sequenceSeries, rhs.episodeOrder, rhs.originalIndex)
    }
}

/// Complete, strongly-typed total order key for one eligible candidate.
public struct CandidateRankKey: Comparable, Sendable {
    public var resume: ResumeRank
    public var head: UnitHeadRankKey
    public var withinUnitIndex: Int
    public var originalIndex: Int

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.resume, lhs.head, lhs.withinUnitIndex, lhs.originalIndex)
            < (rhs.resume, rhs.head, rhs.withinUnitIndex, rhs.originalIndex)
    }
}

/// Ranks playback candidates best-first by computing one `CandidateRankKey`
/// per candidate and sorting once, which is a total order by construction.
///
/// Hard exclusions are dropped before any key is computed and never
/// returned; an empty result means the exclusions exhausted the pool. Soft
/// recency signals only demote.
public func rankPlaybackCandidates(
    _ candidates: [PlaybackCandidate],
    context: PlaybackQueueContext = PlaybackQueueContext()
) -> [PlaybackCandidate] {
    buildRankedEntries(candidates, context: context).map(\.entry.candidate)
}

public struct PlaybackRankingExplanation: Equatable, Sendable {
    /// True when the candidate was hard-excluded and never ranked.
    public var excluded: Bool
    public var id: String
    public var isUnitHead: Bool
    /// The typed rank key used to sort this candidate; `nil` when excluded.
    public var key: CandidateRankKey?
    public var originalIndex: Int
    public var sequenceTag: String?
}

/// Debug/test view of the ranking: the typed keys the sort uses, in ranked
/// order, followed by the hard-excluded candidates.
public func explainPlaybackRanking(
    _ candidates: [PlaybackCandidate],
    context: PlaybackQueueContext = PlaybackQueueContext()
) -> [PlaybackRankingExplanation] {
    let ranked = buildRankedEntries(candidates, context: context).map { ranked in
        PlaybackRankingExplanation(
            excluded: false,
            id: ranked.entry.candidate.id,
            isUnitHead: ranked.head.index == ranked.entry.index,
            key: ranked.key,
            originalIndex: ranked.entry.index,
            sequenceTag: ranked.entry.sequenceTag
        )
    }
    let excluded = partitionPlaybackCandidates(candidates, context: context).excluded.map { excluded in
        PlaybackRankingExplanation(
            excluded: true,
            id: excluded.candidate.id,
            isUnitHead: false,
            key: nil,
            originalIndex: excluded.originalIndex,
            sequenceTag: nil
        )
    }

    return ranked + excluded
}

// MARK: - Date parsing

/// Jellyfin dates are ISO 8601, often with 7 fractional digits, which
/// Foundation's ISO 8601 parser cannot handle directly.
enum JellyfinDate {
    static func parse(_ value: String?) -> Date? {
        guard var value, !value.isEmpty else {
            return nil
        }

        if value.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            value += "T00:00:00Z"
        } else if value.range(of: #"(Z|[+-]\d{2}:?\d{2})$"#, options: .regularExpression) == nil {
            value += "Z"
        }

        if let fraction = value.range(of: #"\.\d+"#, options: .regularExpression) {
            let digits = value[fraction].dropFirst().prefix(3)
            value.replaceSubrange(fraction, with: "." + digits.padding(toLength: 3, withPad: "0", startingAt: 0))
        }

        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }
}

// MARK: - Decoration

/// A candidate with its normalized rank fields, computed once per pass.
struct DecoratedCandidate {
    var candidate: PlaybackCandidate
    var continuation: ContinuationRank
    var episodeOrder: EpisodeOrderKey
    var index: Int
    var playHistory: PlayHistoryRank
    var recentItem: RecencyRank
    var recentSeries: RecencyRank
    var resume: ResumeRank
    var sequenceGroup: Int
    var sequenceSeries: Int
    var sequenceTag: String?

    var withinUnitKey: WithinUnitRankKey {
        WithinUnitRankKey(
            playHistory: playHistory,
            continuation: continuation,
            sequenceSeries: sequenceSeries,
            episodeOrder: episodeOrder,
            originalIndex: index
        )
    }

    var unitHeadKey: UnitHeadRankKey {
        UnitHeadRankKey(
            recentItem: recentItem,
            recentSeries: recentSeries,
            playHistory: playHistory,
            sequenceGroup: sequenceGroup,
            sequenceSeries: sequenceSeries,
            episodeOrder: episodeOrder,
            originalIndex: index
        )
    }
}

private enum SequenceSeriesKey: Hashable {
    case series(tag: String, id: String)
    case item(tag: String, id: String)
}

/// Splits candidates into eligible and hard-excluded before any rank keys
/// are computed, so excluded candidates cannot influence sequence grouping,
/// tag-group order, or original-index tiebreaks.
func partitionPlaybackCandidates(
    _ candidates: [PlaybackCandidate],
    context: PlaybackQueueContext
) -> (eligible: [PlaybackCandidate], excluded: [(candidate: PlaybackCandidate, originalIndex: Int)]) {
    let excludedItemIds = Set(context.excludeItemIds)
    let excludedSeriesIds = Set(context.excludeSeriesIds)
    var eligible: [PlaybackCandidate] = []
    var excluded: [(candidate: PlaybackCandidate, originalIndex: Int)] = []

    for (index, candidate) in candidates.enumerated() {
        let isExcluded =
            excludedItemIds.contains(candidate.id)
            || candidate.seriesId.map(excludedSeriesIds.contains) == true

        if isExcluded {
            excluded.append((candidate, index))
        } else {
            eligible.append(candidate)
        }
    }

    return (eligible, excluded)
}

/// Jellyfin can leave residual position ticks on fully watched items.
private func isResumable(_ candidate: PlaybackCandidate) -> Bool {
    (candidate.playbackPositionTicks ?? 0) > 0 && candidate.played != true
}

/// Soft demotion: ids not played recently sort first; recent ids sort
/// most-recent-last. Nothing is excluded, so playback keeps flowing in small
/// libraries.
private func recencyRank(_ id: String?, _ recentIds: [String]) -> RecencyRank {
    guard let id, let index = recentIds.firstIndex(of: id) else {
        return .notRecent
    }

    return .recent(recentIds.count - index)
}

/// Position of the candidate's series in the recent history (0 = most
/// recent), so the actively watched series keeps playing before its
/// sequence siblings.
private func continuationRank(_ candidate: PlaybackCandidate, _ recentSeriesIds: [String]) -> ContinuationRank {
    guard let seriesId = candidate.seriesId, let index = recentSeriesIds.firstIndex(of: seriesId) else {
        return .none
    }

    return .continuing(index)
}

/// Maps each sequence tag shared by more than one candidate to the earliest
/// index where it occurs. Tags on a single candidate impose no ordering.
private func sharedTagFirstIndexes(_ candidates: [PlaybackCandidate]) -> [String: Int] {
    var counts: [String: Int] = [:]
    var firstIndexes: [String: Int] = [:]

    for (index, candidate) in candidates.enumerated() {
        for tag in candidate.sequenceTags {
            counts[tag, default: 0] += 1
            firstIndexes[tag] = min(firstIndexes[tag] ?? index, index)
        }
    }

    return firstIndexes.filter { (counts[$0.key] ?? 0) > 1 }
}

/// The governing tag of a multi-tag candidate is the one whose group appears
/// earliest, ties broken alphabetically for deterministic keys.
private func governingSequenceTag(_ candidate: PlaybackCandidate, _ sharedTagFirstIndexes: [String: Int]) -> String? {
    let shared: [(tag: String, index: Int)] = candidate.sequenceTags.compactMap { tag in
        sharedTagFirstIndexes[tag].map { (tag: tag, index: $0) }
    }

    return shared.min { left, right in
        left.index == right.index ? left.tag < right.tag : left.index < right.index
    }?.tag
}

private func sequenceSeriesKey(_ candidate: PlaybackCandidate, _ sequenceTag: String?) -> SequenceSeriesKey? {
    guard let sequenceTag else {
        return nil
    }

    return candidate.seriesId.map { .series(tag: sequenceTag, id: $0) } ?? .item(tag: sequenceTag, id: candidate.id)
}

/// Orders the series inside each sequence tag: tag position, then the
/// series' earliest air date, then earliest index. This makes crossover
/// sequences play their series in chronological order.
private func sequenceSeriesRanks(
    _ entries: [(airDate: OptionalLast<Date>, index: Int, sequenceKey: SequenceSeriesKey?, sequenceTag: String?)],
    _ sharedTagFirstIndexes: [String: Int]
) -> [SequenceSeriesKey: Int] {
    struct GroupRank: Comparable {
        var tagGroup: Int
        var firstAirDate: OptionalLast<Date>
        var firstIndex: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.tagGroup, lhs.firstAirDate, lhs.firstIndex) < (rhs.tagGroup, rhs.firstAirDate, rhs.firstIndex)
        }
    }

    var groups: [SequenceSeriesKey: GroupRank] = [:]

    for entry in entries {
        guard let key = entry.sequenceKey, let tag = entry.sequenceTag else {
            continue
        }

        let tagGroup = sharedTagFirstIndexes[tag] ?? entry.index

        if let current = groups[key] {
            groups[key] = GroupRank(
                tagGroup: tagGroup,
                firstAirDate: min(current.firstAirDate, entry.airDate),
                firstIndex: min(current.firstIndex, entry.index)
            )
        } else {
            groups[key] = GroupRank(tagGroup: tagGroup, firstAirDate: entry.airDate, firstIndex: entry.index)
        }
    }

    let ordered = groups.sorted { $0.value < $1.value }

    return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.key, $0.offset) })
}

/// Single decoration pass: every rank field is computed exactly once per
/// candidate before sorting.
func buildRankingEntries(_ candidates: [PlaybackCandidate], context: PlaybackQueueContext) -> [DecoratedCandidate] {
    let sharedTags = sharedTagFirstIndexes(candidates)
    let partials = candidates.enumerated().map { index, candidate in
        let sequenceTag = governingSequenceTag(candidate, sharedTags)

        return (
            airDate: OptionalLast(JellyfinDate.parse(candidate.airDate)),
            index: index,
            sequenceKey: sequenceSeriesKey(candidate, sequenceTag),
            sequenceTag: sequenceTag
        )
    }
    let seriesRanks = sequenceSeriesRanks(partials, sharedTags)

    return zip(candidates, partials).map { candidate, partial in
        let playHistory: PlayHistoryRank =
            JellyfinDate.parse(candidate.lastPlayedDate).map(PlayHistoryRank.played) ?? .neverPlayed

        return DecoratedCandidate(
            candidate: candidate,
            continuation: continuationRank(candidate, context.recentSeriesIds),
            episodeOrder: EpisodeOrderKey(
                season: candidate.seasonIndex,
                episode: candidate.episodeIndex,
                airDate: partial.airDate.value
            ),
            index: partial.index,
            playHistory: playHistory,
            recentItem: recencyRank(candidate.id, context.recentItemIds),
            recentSeries: recencyRank(candidate.seriesId, context.recentSeriesIds),
            resume: isResumable(candidate) ? .resumable : .notResumable,
            sequenceGroup: partial.sequenceTag.flatMap { sharedTags[$0] } ?? partial.index,
            sequenceSeries: partial.sequenceKey.flatMap { seriesRanks[$0] } ?? partial.index,
            sequenceTag: partial.sequenceTag
        )
    }
}

// MARK: - Sequence units

struct SequenceUnitPlacement {
    var head: DecoratedCandidate
    var withinUnitIndex: Int
}

/// Every candidate belongs to exactly one sequence unit: all candidates
/// sharing its governing tag, or a singleton of itself. A unit competes
/// against outsiders through its head and its members keep their
/// within-unit order behind it. Keyed by candidate index.
func buildSequenceUnitPlacements(_ entries: [DecoratedCandidate]) -> [Int: SequenceUnitPlacement] {
    var units: [String: [DecoratedCandidate]] = [:]
    var placements: [Int: SequenceUnitPlacement] = [:]

    for entry in entries {
        if let tag = entry.sequenceTag {
            units[tag, default: []].append(entry)
        } else {
            placements[entry.index] = SequenceUnitPlacement(head: entry, withinUnitIndex: 0)
        }
    }

    for members in units.values {
        let ordered = members.sorted { $0.withinUnitKey < $1.withinUnitKey }

        for (withinUnitIndex, entry) in ordered.enumerated() {
            placements[entry.index] = SequenceUnitPlacement(head: ordered[0], withinUnitIndex: withinUnitIndex)
        }
    }

    return placements
}

struct RankedEntry {
    var entry: DecoratedCandidate
    var head: DecoratedCandidate
    var key: CandidateRankKey
}

/// Assembles `CandidateRankKey` for every eligible candidate and sorts once.
/// This is the single code path behind both ranking and explanation.
func buildRankedEntries(_ candidates: [PlaybackCandidate], context: PlaybackQueueContext) -> [RankedEntry] {
    let entries = buildRankingEntries(partitionPlaybackCandidates(candidates, context: context).eligible, context: context)
    let placements = buildSequenceUnitPlacements(entries)

    return
        entries
        .map { entry in
            let placement = placements[entry.index] ?? SequenceUnitPlacement(head: entry, withinUnitIndex: 0)

            return RankedEntry(
                entry: entry,
                head: placement.head,
                key: CandidateRankKey(
                    resume: entry.resume,
                    head: placement.head.unitHeadKey,
                    withinUnitIndex: placement.withinUnitIndex,
                    originalIndex: entry.index
                )
            )
        }
        .sorted { $0.key < $1.key }
}
