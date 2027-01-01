import Testing

@testable import MeercastKit

private func ranked(_ candidates: [PlaybackCandidate], _ context: PlaybackQueueContext = PlaybackQueueContext()) -> [String] {
    rankPlaybackCandidates(candidates, context: context).map(\.id)
}

private func candidate(
    _ id: String,
    airDate: String? = nil,
    episode: Int? = nil,
    lastPlayed: String? = nil,
    ticks: Int64? = nil,
    played: Bool? = nil,
    season: Int? = nil,
    series: String? = nil,
    tags: [String] = []
) -> PlaybackCandidate {
    PlaybackCandidate(
        id: id,
        airDate: airDate,
        episodeIndex: episode,
        lastPlayedDate: lastPlayed,
        playbackPositionTicks: ticks,
        played: played,
        seasonIndex: season,
        seriesId: series,
        sequenceTags: tags
    )
}

private func recentSeries(_ ids: String...) -> PlaybackQueueContext {
    PlaybackQueueContext(recentSeriesIds: ids)
}

@Suite struct PlaybackCandidateRankerTests {
    @Test func prefersUnfinishedCandidatesBeforeEveryOtherCriterion() {
        #expect(
            ranked(
                [
                    candidate("different-show-never-played", series: "show-2"),
                    candidate("unfinished-same-show-played", lastPlayed: "2026-06-01T12:00:00.000Z", ticks: 120_000_000, series: "show-1"),
                ],
                recentSeries("show-1")
            ) == ["unfinished-same-show-played", "different-show-never-played"]
        )
    }

    @Test func demotesRecentlyPlayedSeriesButKeepsThemAsFallback() {
        #expect(
            ranked([candidate("same-show", series: "show-1"), candidate("different-show", series: "show-2")], recentSeries("show-1"))
                == ["different-show", "same-show"]
        )
    }

    @Test func continuesARecentSeriesBeforeAnotherSeriesInTheSameSequence() {
        #expect(
            ranked(
                [
                    candidate("other-show-first-episode", airDate: "2026-01-01T00:00:00.000Z", series: "show-2", tags: ["shared-sequence"]),
                    candidate("current-show-next-episode", airDate: "2026-01-01T00:00:00.000Z", series: "show-1", tags: ["shared-sequence"]),
                ],
                recentSeries("show-1")
            ) == ["current-show-next-episode", "other-show-first-episode"]
        )
    }

    @Test func doesNotReplayAWatchedSameSequenceEpisodeBeforeAnUnwatchedOne() {
        #expect(
            ranked(
                [
                    candidate("other-show-first-episode", series: "show-2", tags: ["shared-sequence"]),
                    candidate("current-show-old-episode", lastPlayed: "2026-06-01T12:00:00.000Z", series: "show-1", tags: ["shared-sequence"]),
                ],
                recentSeries("show-1")
            ) == ["other-show-first-episode", "current-show-old-episode"]
        )
    }

    @Test func stillDemotesARecentSeriesAcrossDifferentSequences() {
        #expect(
            ranked(
                [
                    candidate("current-show-next-episode", series: "show-1", tags: ["sequence-a"]),
                    candidate("other-show-first-episode", series: "show-2", tags: ["sequence-b"]),
                ],
                recentSeries("show-1")
            ) == ["other-show-first-episode", "current-show-next-episode"]
        )
    }

    @Test func ordersRecentlyPlayedSeriesMostRecentLast() {
        #expect(
            ranked(
                [candidate("show-a", series: "show-1"), candidate("show-b", series: "show-2"), candidate("show-c", series: "show-3")],
                recentSeries("show-2", "show-1")
            ) == ["show-c", "show-a", "show-b"]
        )
    }

    @Test func breaksTheABABCycleByDemotingRecentSeries() {
        #expect(
            ranked(
                [candidate("a-next", series: "show-a"), candidate("b-next", series: "show-b"), candidate("c-next", series: "show-c")],
                recentSeries("show-b", "show-a")
            ).first == "c-next"
        )
    }

    @Test func neverFullyBlocksASeriesWhenEveryCandidatePlayedRecently() {
        #expect(
            ranked([candidate("show-a", series: "show-1"), candidate("show-b", series: "show-2")], recentSeries("show-2", "show-1"))
                == ["show-a", "show-b"]
        )
    }

    @Test func doesNotDemoteCandidatesWithoutSeriesId() {
        #expect(ranked([candidate("same-show", series: "show-1"), candidate("missing-series")], recentSeries("show-1")) == ["missing-series", "same-show"])
    }

    @Test func treatsMissingOrUnparseableLastPlayedDatesAsNeverPlayed() {
        #expect(
            ranked([
                candidate("played", lastPlayed: "2026-06-01T12:00:00.000Z"),
                candidate("unparseable", lastPlayed: "not-a-date"),
                candidate("missing"),
            ]) == ["unparseable", "missing", "played"]
        )
    }

    @Test func prefersLeastRecentlyPlayedCandidates() {
        #expect(
            ranked([candidate("recent", lastPlayed: "2026-06-01T12:00:00.000Z"), candidate("oldest", lastPlayed: "2026-01-01T12:00:00.000Z")])
                == ["oldest", "recent"]
        )
    }

    @Test func parsesJellyfinSevenDigitFractionalDates() {
        #expect(
            ranked([
                candidate("recent", lastPlayed: "2026-06-01T12:00:00.0000000Z"),
                candidate("oldest", lastPlayed: "2026-01-01T12:00:00.1234567Z"),
            ]) == ["oldest", "recent"]
        )
    }

    @Test func ordersSharedSequenceTagsByGroupAndAirDate() {
        #expect(
            ranked([
                candidate("episode-iv", airDate: "1977-05-25T00:00:00.000Z", tags: ["starwars"]),
                candidate("episode-i", airDate: "1999-05-19T00:00:00.000Z", tags: ["starwars"]),
                candidate("episode-ii", airDate: "2002-05-16T00:00:00.000Z", tags: ["starwars"]),
            ]) == ["episode-iv", "episode-i", "episode-ii"]
        )
    }

    @Test func ordersSameSequenceSeriesByFirstAirDateThenEpisodeOrder() {
        #expect(
            ranked([
                candidate("earlier-show-episode-2", airDate: "2026-01-08T00:00:00.000Z", episode: 2, season: 1, series: "show-1", tags: ["shared-sequence"]),
                candidate("later-show-episode-1", airDate: "2027-01-01T00:00:00.000Z", episode: 1, season: 1, series: "show-2", tags: ["shared-sequence"]),
                candidate("earlier-show-episode-1", airDate: "2026-01-01T00:00:00.000Z", episode: 1, season: 1, series: "show-1", tags: ["shared-sequence"]),
            ]) == ["earlier-show-episode-1", "earlier-show-episode-2", "later-show-episode-1"]
        )
    }

    @Test func keepsRecencyAheadOfSharedSequenceDate() {
        #expect(
            ranked([
                candidate("recent-episode-iv", airDate: "1977-05-25T00:00:00.000Z", lastPlayed: "2026-06-01T12:00:00.000Z", tags: ["starwars"]),
                candidate("old-episode-i", airDate: "1999-05-19T00:00:00.000Z", lastPlayed: "2026-01-01T12:00:00.000Z", tags: ["starwars"]),
            ]) == ["old-episode-i", "recent-episode-iv"]
        )
    }

    @Test func preservesJellyfinOrderAsTheFinalTieBreaker() {
        #expect(ranked([candidate("first", series: "show-2"), candidate("second", series: "show-3")]) == ["first", "second"])
    }

    @Test func coversTheFullRankingPolicyInOneMixedList() {
        #expect(
            ranked(
                [
                    candidate("episode-i-never-played", airDate: "1999-05-19T00:00:00.000Z", series: "movie-series", tags: ["starwars"]),
                    candidate("same-show-never-played", series: "show-1"),
                    candidate("recently-played", lastPlayed: "2026-06-01T12:00:00.000Z", series: "show-2"),
                    candidate("episode-iv-never-played", airDate: "1977-05-25T00:00:00.000Z", series: "movie-series", tags: ["starwars"]),
                    candidate("unfinished-same-show", lastPlayed: "2026-05-01T12:00:00.000Z", ticks: 90_000_000, series: "show-1"),
                    candidate("old-played", lastPlayed: "2026-01-01T12:00:00.000Z", series: "show-3"),
                ],
                recentSeries("show-1")
            ) == [
                "unfinished-same-show",
                "episode-iv-never-played",
                "episode-i-never-played",
                "old-played",
                "recently-played",
                "same-show-never-played",
            ]
        )
    }

    @Test func returnsAnEmptyListWithoutCandidates() {
        #expect(ranked([]).isEmpty)
    }

    @Test func pushRecentSeriesPrependsDeduplicatesAndCaps() {
        #expect(pushRecentSeries(["show-1"], "show-2") == ["show-2", "show-1"])
        #expect(pushRecentSeries(["show-2", "show-1"], "show-1") == ["show-1", "show-2"])
        #expect(pushRecentSeries(["show-1"], nil) == ["show-1"])
        #expect(pushRecentSeries([], nil).isEmpty)

        let next = pushRecentSeries((0..<recentSeriesHistoryLimit).map { "show-\($0)" }, "newest")

        #expect(next.count == recentSeriesHistoryLimit)
        #expect(next.first == "newest")
        #expect(!next.contains("show-\(recentSeriesHistoryLimit - 1)"))
    }

    @Test func pushRecentItemPrependsDeduplicatesAndCaps() {
        #expect(pushRecentItem(["item-1"], "item-2") == ["item-2", "item-1"])
        #expect(pushRecentItem(["item-2", "item-1"], "item-1") == ["item-1", "item-2"])
        #expect(pushRecentItem(["item-1"], nil) == ["item-1"])

        let next = pushRecentItem((0..<recentItemHistoryLimit).map { "item-\($0)" }, "newest")

        #expect(next.count == recentItemHistoryLimit)
        #expect(next.first == "newest")
        #expect(!next.contains("item-\(recentItemHistoryLimit - 1)"))
    }
}

@Suite struct RankingPipelineTests {
    @Test func resolvesTheOldComparatorCycleDeterministically() {
        // A < B via continuation, B < C and C < A via recent-series rank. The
        // {A, B} unit ranks where its head A ranks, so the less-recent
        // singleton C wins, then the unit in head-first order.
        #expect(
            ranked(
                [candidate("A", series: "sA", tags: ["T"]), candidate("B", series: "sB", tags: ["T"]), candidate("C", series: "sC")],
                recentSeries("sA", "sC")
            ) == ["C", "A", "B"]
        )
    }

    @Test func doesNotRankPlayedItemsAsResumableDespiteResidualTicks() {
        #expect(
            ranked([
                candidate("played-with-residual-ticks", lastPlayed: "2026-01-01T12:00:00.000Z", ticks: 500, played: true),
                candidate("genuinely-unfinished", lastPlayed: "2026-06-01T12:00:00.000Z", ticks: 90_000_000),
            ]) == ["genuinely-unfinished", "played-with-residual-ticks"]
        )
    }

    @Test func treatsTicksAsResumableWhenThePlayedFlagIsAbsent() {
        #expect(
            ranked([candidate("never-played"), candidate("unfinished", lastPlayed: "2026-06-01T12:00:00.000Z", ticks: 90_000_000)])
                == ["unfinished", "never-played"]
        )
    }

    @Test func preservesInputOrderForFullyTiedCandidates() {
        #expect(ranked([candidate("first"), candidate("second"), candidate("third")]) == ["first", "second", "third"])
    }

    @Test func ranksIdenticallyWithAndWithoutAnEmptyRecentItemHistory() {
        let candidates = [
            candidate("a", series: "show-1", tags: ["saga"]),
            candidate("b", series: "show-2", tags: ["saga"]),
            candidate("c", lastPlayed: "2026-06-01T12:00:00.000Z"),
            candidate("d"),
        ]

        #expect(ranked(candidates, recentSeries("show-1")) == ranked(candidates, PlaybackQueueContext(recentItemIds: [], recentSeriesIds: ["show-1"])))
    }

    @Test func returnsALosslessPermutationForASeriesSizedPool() {
        var random = Mulberry32(seed: 0xC0FFEE)
        let candidates = (0..<1_000).map { randomCandidate("item-\($0)", &random) }
        let result = ranked(candidates, recentSeries("series-1", "series-3"))

        #expect(result.count == candidates.count)
        #expect(Set(result).count == candidates.count)
    }

    @Test func assignsKeysThatFormATotalOrderOverRandomPools() {
        var random = Mulberry32(seed: 0x5EED)

        for _ in 0..<200 {
            let size = 3 + Int(random.next() * 23)
            let candidates = (0..<size).map { randomCandidate("item-\($0)", &random) }
            let recent = ["series-1", "series-2", "series-3"].filter { _ in random.next() < 0.5 }
            let keys = explainPlaybackRanking(candidates, context: PlaybackQueueContext(recentSeriesIds: recent)).compactMap(\.key)

            for (index, x) in keys.enumerated() {
                for y in keys {
                    #expect(!(x < y && y < x))

                    for z in keys where x <= y && y <= z {
                        #expect(x <= z)
                    }
                }

                if index > 0 {
                    #expect(keys[index - 1] <= x)
                }
            }
        }
    }

    @Test func explainsTheRankingWithTypedKeys() throws {
        let explanations = explainPlaybackRanking(
            [
                candidate("episode-i", airDate: "1999-05-19T00:00:00.000Z", tags: ["starwars"]),
                candidate("episode-iv", airDate: "1977-05-25T00:00:00.000Z", tags: ["starwars"]),
                candidate("recent-show-episode", series: "show-1"),
            ],
            context: recentSeries("show-1")
        )

        #expect(explanations.map(\.id) == ["episode-iv", "episode-i", "recent-show-episode"])

        let head = explanations[0]
        let member = explanations[1]
        let headKey = try #require(head.key)
        let memberKey = try #require(member.key)
        let recentKey = try #require(explanations[2].key)

        #expect(head.isUnitHead)
        #expect(headKey.head.recentSeries == .notRecent)
        #expect(headKey.resume == .notResumable)
        #expect(headKey.withinUnitIndex == 0)
        #expect(!member.isUnitHead)
        #expect(memberKey.head.originalIndex == headKey.head.originalIndex)
        #expect(memberKey.withinUnitIndex == 1)
        #expect(recentKey.head.recentSeries == .recent(1))
    }

    @Test func demotesRecentlyCompletedItemsMostRecentLast() {
        #expect(
            ranked([candidate("just-watched-movie"), candidate("fresh-movie")], PlaybackQueueContext(recentItemIds: ["just-watched-movie"])) == [
                "fresh-movie", "just-watched-movie",
            ])
        #expect(
            ranked([candidate("newest"), candidate("older"), candidate("fresh")], PlaybackQueueContext(recentItemIds: ["newest", "older"])) == [
                "fresh", "older", "newest",
            ])
    }

    @Test func demotesASequenceUnitWhenItsHeadWasRecentlyCompleted() {
        #expect(
            ranked(
                [
                    candidate("recent-head", series: "show-1", tags: ["saga"]),
                    candidate("recent-member", series: "show-1", tags: ["saga"]),
                    candidate("fresh-head", series: "show-2", tags: ["other"]),
                    candidate("fresh-member", series: "show-2", tags: ["other"]),
                ],
                PlaybackQueueContext(recentItemIds: ["recent-head"])
            ) == ["fresh-head", "fresh-member", "recent-head", "recent-member"]
        )
    }

    @Test func keepsWithinUnitEpisodeOrderRegardlessOfItemRecency() {
        #expect(
            ranked(
                [
                    candidate("episode-2", episode: 2, season: 1, series: "show-1", tags: ["saga"]),
                    candidate("episode-1", episode: 1, season: 1, series: "show-1", tags: ["saga"]),
                ],
                PlaybackQueueContext(recentItemIds: ["episode-1"])
            ) == ["episode-1", "episode-2"]
        )
    }

    @Test func hardExcludesItemsAndSeries() {
        #expect(
            ranked(
                [candidate("excluded-item"), candidate("excluded-episode", series: "excluded-show"), candidate("eligible")],
                PlaybackQueueContext(excludeItemIds: ["excluded-item"], excludeSeriesIds: ["excluded-show"])
            ) == ["eligible"]
        )
        #expect(ranked([candidate("only")], PlaybackQueueContext(excludeItemIds: ["only"])).isEmpty)
    }

    @Test func keepsExcludedCandidatesOutOfSequenceGrouping() {
        #expect(
            ranked(
                [candidate("plain"), candidate("excluded", tags: ["saga"]), candidate("tagged-survivor", tags: ["saga"])],
                PlaybackQueueContext(excludeItemIds: ["excluded"])
            ) == ["plain", "tagged-survivor"]
        )
    }

    @Test func explainsExcludedCandidatesAfterRankedEntries() {
        let explanations = explainPlaybackRanking(
            [candidate("excluded-item"), candidate("eligible")], context: PlaybackQueueContext(excludeItemIds: ["excluded-item"]))

        #expect(explanations.map(\.id) == ["eligible", "excluded-item"])
        #expect(explanations.map(\.excluded) == [false, true])
        #expect(explanations[1].key == nil)
        #expect(explanations[1].originalIndex == 0)
    }

    @Test func explainsItemRecencyWithATypedKey() {
        let explanations = explainPlaybackRanking(
            [candidate("just-watched"), candidate("fresh")], context: PlaybackQueueContext(recentItemIds: ["just-watched"]))

        #expect(explanations.map(\.id) == ["fresh", "just-watched"])
        #expect(explanations[0].key?.head.recentItem == .notRecent)
        #expect(explanations[1].key?.head.recentItem == .recent(1))
    }
}

@Suite struct SequenceUnitTests {
    private func placements(_ candidates: [PlaybackCandidate], recent: [String] = []) -> [String: (head: String, index: Int)] {
        let entries = buildRankingEntries(candidates, context: PlaybackQueueContext(recentSeriesIds: recent))
        let placements = buildSequenceUnitPlacements(entries)

        return Dictionary(
            uniqueKeysWithValues: entries.map { entry in
                let placement = placements[entry.index]!

                return (entry.candidate.id, (placement.head.candidate.id, placement.withinUnitIndex))
            }
        )
    }

    @Test func selectsANeverPlayedMemberAsUnitHead() {
        let result = placements([
            candidate("played", lastPlayed: "2026-06-01T12:00:00.000Z", series: "show-1", tags: ["saga"]),
            candidate("never-played", series: "show-2", tags: ["saga"]),
        ])

        #expect(result["played"]?.head == "never-played")
        #expect(result["played"]?.index == 1)
        #expect(result["never-played"]?.head == "never-played")
        #expect(result["never-played"]?.index == 0)
    }

    @Test func breaksHeadTiesByContinuationOfTheMostRecentSeries() {
        let result = placements(
            [candidate("other-show", series: "show-2", tags: ["saga"]), candidate("current-show", series: "show-1", tags: ["saga"])],
            recent: ["show-1"]
        )

        #expect(result["current-show"]?.head == "current-show")
        #expect(result["other-show"]?.index == 1)
    }

    @Test func placesCandidatesWithoutASharedTagInSingletonUnits() {
        let result = placements([candidate("movie"), candidate("unshared-tag", tags: ["only-here"])])

        #expect(result["movie"]?.head == "movie")
        #expect(result["unshared-tag"]?.head == "unshared-tag")
        #expect(result["unshared-tag"]?.index == 0)
    }

    @Test func governsMultiTagCandidatesByTheEarliestGroup() {
        let result = placements([
            candidate("late-first", tags: ["late"]),
            candidate("early-first", tags: ["early"]),
            candidate("early-second", tags: ["early"]),
            // "late" first appears at index 0 vs "early" at 1, so "late" governs.
            candidate("both-tags", tags: ["early", "late"]),
        ])

        #expect(result["both-tags"]?.head == "late-first")
        #expect(result["early-second"]?.head == "early-first")
    }

    @Test func ordersUnitMembersByEpisodeOrderWhenHistoryTies() {
        let result = placements([
            candidate("episode-2", airDate: "2026-01-08T00:00:00.000Z", episode: 2, season: 1, series: "show-1", tags: ["saga"]),
            candidate("episode-1", airDate: "2026-01-01T00:00:00.000Z", episode: 1, season: 1, series: "show-1", tags: ["saga"]),
        ])

        #expect(result["episode-1"]?.head == "episode-1")
        #expect(result["episode-1"]?.index == 0)
        #expect(result["episode-2"]?.index == 1)
    }
}

struct Mulberry32 {
    var state: UInt32

    init(seed: UInt32) {
        state = seed
    }

    mutating func next() -> Double {
        state = state &+ 0x6D2B_79F5

        var t = (state ^ (state >> 15)) &* (1 | state)

        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t

        return Double(t ^ (t >> 14)) / 4_294_967_296
    }
}

private func randomCandidate(_ id: String, _ random: inout Mulberry32) -> PlaybackCandidate {
    func maybe<T>(_ value: T) -> T? {
        random.next() < 0.5 ? value : nil
    }

    let year = 2000 + Int(random.next() * 26)
    let day = 1 + Int(random.next() * 28)
    var tags = ["tag-\(Int(random.next() * 3))"]

    if random.next() < 0.2 {
        tags.append("tag-\(Int(random.next() * 3))")
    }

    return PlaybackCandidate(
        id: id,
        airDate: maybe("\(year)-01-01T00:00:00.000Z"),
        episodeIndex: maybe(Int(random.next() * 10)),
        lastPlayedDate: maybe("2026-0\(1 + Int(random.next() * 5))-\(String(format: "%02d", day))T00:00:00.000Z"),
        playbackPositionTicks: maybe(Int64(random.next() * 100_000_000)),
        played: maybe(random.next() < 0.5),
        seasonIndex: maybe(Int(random.next() * 3)),
        seriesId: maybe("series-\(Int(random.next() * 5))"),
        sequenceTags: maybe(tags) ?? []
    )
}
