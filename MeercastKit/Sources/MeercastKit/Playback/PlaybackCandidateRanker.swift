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

/// Ranks playback candidates best-first by computing one numeric key tuple
/// per candidate and sorting once, which is a total order by construction.
///
/// Hard exclusions are dropped before any key is computed and never
/// returned; an empty result means the exclusions exhausted the pool. Soft
/// recency signals only demote.
///
/// Every candidate belongs to exactly one sequence unit: the group sharing
/// its governing sequence tag, or a singleton of itself. Members are ordered
/// within their unit (play history, then continuation of the actively
/// watched series, then episode order) and the first member is the head,
/// the item that would actually play. The final tuple is
///
///     [resume, ...head keys, within-unit index, original index]
///
/// which applies the policy in priority order:
///
/// 1. Resumable items first (real progress ticks and not marked played).
/// 2. Units placed where their head ranks: recently completed items demoted
///    first, then recently played series, never-played before played,
///    least-recently-played first, then sequence grouping by tag, series
///    start date, and episode order.
/// 3. Unit members follow their head in within-unit order.
/// 4. Original Jellyfin order as the final tiebreaker, which carries the
///    server's randomized sample order through otherwise tied candidates.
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
    /// Named sort keys. `resume`, `withinUnitIndex`, and `originalIndex`
    /// describe the candidate itself; the stage-named keys in between
    /// (through `headOriginalIndex`) belong to its unit head. Empty for
    /// excluded candidates.
    public var keys: [String: Double]
    public var originalIndex: Int
    public var sequenceTag: String?
    public var tuple: [Double]
}

/// Debug/test view of the ranking: the tuples the sort uses, labeled by
/// stage name, in ranked order, followed by the hard-excluded candidates.
public func explainPlaybackRanking(
    _ candidates: [PlaybackCandidate],
    context: PlaybackQueueContext = PlaybackQueueContext()
) -> [PlaybackRankingExplanation] {
    let ranked = buildRankedEntries(candidates, context: context).map { ranked in
        var keys: [String: Double] = ["resume": ranked.tuple[0]]

        for (index, stage) in unitHeadStages.enumerated() {
            keys[stage.name == "originalIndex" ? "headOriginalIndex" : stage.name] = ranked.tuple[index + 1]
        }

        keys["withinUnitIndex"] = Double(ranked.withinUnitIndex)
        keys["originalIndex"] = Double(ranked.entry.index)

        return PlaybackRankingExplanation(
            excluded: false,
            id: ranked.entry.candidate.id,
            isUnitHead: ranked.head.index == ranked.entry.index,
            keys: keys,
            originalIndex: ranked.entry.index,
            sequenceTag: ranked.entry.sequenceTag,
            tuple: ranked.tuple
        )
    }
    let excluded = partitionPlaybackCandidates(candidates, context: context).excluded.map { excluded in
        PlaybackRankingExplanation(
            excluded: true,
            id: excluded.candidate.id,
            isUnitHead: false,
            keys: [:],
            originalIndex: excluded.originalIndex,
            sequenceTag: nil,
            tuple: []
        )
    }

    return ranked + excluded
}

// MARK: - Rank keys

/// Every rank key is a number and every comparison is ascending, so these
/// sentinels encode the missing-value policy: never-played items surface
/// first, items missing ordering metadata sort last.
enum RankKey {
    static let neverPlayed = -Double.infinity
    static let missingLast = Double(Int64.max)
    /// Ids absent from a recent history sort first (soft demotion).
    static let notRecent: Double = -1
    /// Candidates that do not continue a recently played series sort last.
    static let noContinuation = Double(Int64.max)

    static func date(_ value: String?, fallback: Double = missingLast) -> Double {
        JellyfinDate.timestamp(value) ?? fallback
    }

    static func number(_ value: Int?) -> Double {
        value.map(Double.init) ?? missingLast
    }
}

func compareTuple(_ left: [Double], _ right: [Double]) -> Int {
    for (leftKey, rightKey) in zip(left, right) where leftKey != rightKey {
        return leftKey < rightKey ? -1 : 1
    }

    return 0
}

/// Jellyfin dates are ISO 8601, often with 7 fractional digits, which
/// the ISO 8601 parsers cannot handle directly.
enum JellyfinDate {
    /// Milliseconds since 1970, or nil when missing or unparseable.
    static func timestamp(_ value: String?) -> Double? {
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

        let date =
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))

        return date.map { $0.timeIntervalSince1970 * 1000 }
    }
}

// MARK: - Decoration

/// A candidate with its normalized rank keys, computed once per pass.
struct DecoratedCandidate {
    var airDate: Double
    var candidate: PlaybackCandidate
    var continuation: Double
    var episode: Double
    var index: Int
    var playHistory: Double
    var recentItem: Double
    var recentSeries: Double
    var resume: Double
    var season: Double
    var sequenceGroup: Double
    var sequenceSeries: Double
    var sequenceTag: String?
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

/// Soft demotion: ids not played recently rank `notRecent` (first); recent
/// ids rank higher the more recently they played, so the most recent sorts
/// last. Nothing is excluded, so playback keeps flowing in small libraries.
private func recencyRank(_ id: String?, _ recentIds: [String]) -> Double {
    guard let id, let index = recentIds.firstIndex(of: id) else {
        return RankKey.notRecent
    }

    return Double(recentIds.count - index)
}

/// Position of the candidate's series in the recent history (0 = most
/// recent), so the actively watched series keeps playing before its
/// sequence siblings.
private func continuationRank(_ candidate: PlaybackCandidate, _ recentSeriesIds: [String]) -> Double {
    guard let seriesId = candidate.seriesId, let index = recentSeriesIds.firstIndex(of: seriesId) else {
        return RankKey.noContinuation
    }

    return Double(index)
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

private func sequenceSeriesKey(_ candidate: PlaybackCandidate, _ sequenceTag: String?) -> String? {
    guard let sequenceTag else {
        return nil
    }

    return candidate.seriesId.map { "\(sequenceTag)\0series\0\($0)" } ?? "\(sequenceTag)\0item\0\(candidate.id)"
}

/// Orders the series inside each sequence tag: tag position, then the
/// series' earliest air date, then earliest index. This makes crossover
/// sequences play their series in chronological order.
private func sequenceSeriesRanks(
    _ entries: [(airDate: Double, index: Int, sequenceKey: String?, sequenceTag: String?)],
    _ sharedTagFirstIndexes: [String: Int]
) -> [String: Int] {
    var groups: [String: (firstAirDate: Double, firstIndex: Int, tagGroup: Int)] = [:]

    for entry in entries {
        guard let key = entry.sequenceKey, let tag = entry.sequenceTag else {
            continue
        }

        let current = groups[key]

        groups[key] = (
            firstAirDate: min(current?.firstAirDate ?? .greatestFiniteMagnitude, entry.airDate),
            firstIndex: min(current?.firstIndex ?? entry.index, entry.index),
            tagGroup: sharedTagFirstIndexes[tag] ?? entry.index
        )
    }

    let ordered = groups.sorted { left, right in
        compareTuple(
            [Double(left.value.tagGroup), left.value.firstAirDate, Double(left.value.firstIndex)],
            [Double(right.value.tagGroup), right.value.firstAirDate, Double(right.value.firstIndex)]
        ) < 0
    }

    return Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.key, $0.offset) })
}

/// Single decoration pass: every rank key is computed exactly once per
/// candidate before sorting.
func buildRankingEntries(_ candidates: [PlaybackCandidate], context: PlaybackQueueContext) -> [DecoratedCandidate] {
    let sharedTags = sharedTagFirstIndexes(candidates)
    let partials = candidates.enumerated().map { index, candidate in
        let sequenceTag = governingSequenceTag(candidate, sharedTags)

        return (
            airDate: RankKey.date(candidate.airDate),
            index: index,
            sequenceKey: sequenceSeriesKey(candidate, sequenceTag),
            sequenceTag: sequenceTag
        )
    }
    let seriesRanks = sequenceSeriesRanks(partials, sharedTags)

    return zip(candidates, partials).map { candidate, partial in
        DecoratedCandidate(
            airDate: partial.airDate,
            candidate: candidate,
            continuation: continuationRank(candidate, context.recentSeriesIds),
            episode: RankKey.number(candidate.episodeIndex),
            index: partial.index,
            playHistory: RankKey.date(candidate.lastPlayedDate, fallback: RankKey.neverPlayed),
            recentItem: recencyRank(candidate.id, context.recentItemIds),
            recentSeries: recencyRank(candidate.seriesId, context.recentSeriesIds),
            resume: isResumable(candidate) ? 0 : 1,
            season: RankKey.number(candidate.seasonIndex),
            sequenceGroup: Double(partial.sequenceTag.flatMap { sharedTags[$0] } ?? partial.index),
            sequenceSeries: Double(partial.sequenceKey.flatMap { seriesRanks[$0] } ?? partial.index),
            sequenceTag: partial.sequenceTag
        )
    }
}

// MARK: - Stages

/// One ascending numeric key extracted from a decorated candidate. The
/// ordered stage lists below define the ranking policy.
struct RankStage: Sendable {
    var name: String
    var key: @Sendable (DecoratedCandidate) -> Double
}

private let playHistoryStage = RankStage(name: "playHistory") { $0.playHistory }
private let sequenceSeriesStage = RankStage(name: "sequenceSeries") { $0.sequenceSeries }
private let seasonStage = RankStage(name: "season") { $0.season }
private let episodeStage = RankStage(name: "episode") { $0.episode }
private let airDateStage = RankStage(name: "airDate") { $0.airDate }
private let originalIndexStage = RankStage(name: "originalIndex") { Double($0.index) }

/// Orders members inside one sequence unit: play history before
/// continuation (resume the series you are actively watching), then episode
/// order. The first member is the unit head.
let withinUnitStages: [RankStage] = [
    playHistoryStage,
    RankStage(name: "continuation") { $0.continuation },
    sequenceSeriesStage,
    seasonStage,
    episodeStage,
    airDateStage,
    originalIndexStage,
]

/// Orders units against each other by their head's keys: recent-item
/// variety first, then recent-series variety, then play history, then
/// sequence/episode order.
let unitHeadStages: [RankStage] = [
    RankStage(name: "recentItem") { $0.recentItem },
    RankStage(name: "recentSeries") { $0.recentSeries },
    playHistoryStage,
    RankStage(name: "sequenceGroup") { $0.sequenceGroup },
    sequenceSeriesStage,
    seasonStage,
    episodeStage,
    airDateStage,
    originalIndexStage,
]

func stageTuple(_ stages: [RankStage], _ entry: DecoratedCandidate) -> [Double] {
    stages.map { $0.key(entry) }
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
        let ordered = members.sorted {
            compareTuple(stageTuple(withinUnitStages, $0), stageTuple(withinUnitStages, $1)) < 0
        }

        for (withinUnitIndex, entry) in ordered.enumerated() {
            placements[entry.index] = SequenceUnitPlacement(head: ordered[0], withinUnitIndex: withinUnitIndex)
        }
    }

    return placements
}

struct RankedEntry {
    var entry: DecoratedCandidate
    var head: DecoratedCandidate
    var tuple: [Double]
    var withinUnitIndex: Int
}

/// Assembles `[resume(self), ...unitHeadStages(head), withinUnitIndex,
/// index(self)]` for every eligible candidate and sorts by it. This is the
/// single code path behind both ranking and explanation.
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
                tuple: [entry.resume] + stageTuple(unitHeadStages, placement.head)
                    + [Double(placement.withinUnitIndex), Double(entry.index)],
                withinUnitIndex: placement.withinUnitIndex
            )
        }
        .sorted { compareTuple($0.tuple, $1.tuple) < 0 }
}
