import { expect, it } from "@jest/globals";

import {
  explainPlaybackRanking,
  type PlaybackCandidate,
  rankPlaybackCandidates,
} from "../../PlaybackCandidateRanker";
import { compareTuple } from "../keys";

it("resolves the old comparator's intransitive cycle deterministically", () => {
  // The previous branching comparator cycled on this triple: A < B via the
  // same-sequence continuation rule, B < C and C < A via recent-series rank,
  // so sort output depended on the JS engine and input order. The unit model
  // defines it: the {A, B} unit ranks where its head A ranks (recentSeries 2),
  // so the less-recent singleton C wins, then the unit in head-first order.
  expect(
    rankPlaybackCandidates(
      [
        { id: "A", sequenceTags: ["T"], seriesId: "sA" },
        { id: "B", sequenceTags: ["T"], seriesId: "sB" },
        { id: "C", seriesId: "sC" },
      ],
      { recentSeriesIds: ["sA", "sC"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["C", "A", "B"]);
});

it("does not rank items marked played as resumable despite residual ticks", () => {
  expect(
    rankPlaybackCandidates([
      {
        id: "played-with-residual-ticks",
        lastPlayedDate: "2026-01-01T12:00:00.000Z",
        playbackPositionTicks: 500,
        played: true,
      },
      {
        id: "genuinely-unfinished",
        lastPlayedDate: "2026-06-01T12:00:00.000Z",
        playbackPositionTicks: 90_000_000,
      },
    ]).map((candidate) => candidate.id),
  ).toEqual(["genuinely-unfinished", "played-with-residual-ticks"]);
});

it("keeps treating ticks as resumable when the played flag is absent", () => {
  expect(
    rankPlaybackCandidates([
      { id: "never-played" },
      {
        id: "unfinished",
        lastPlayedDate: "2026-06-01T12:00:00.000Z",
        playbackPositionTicks: 90_000_000,
      },
    ]).map((candidate) => candidate.id),
  ).toEqual(["unfinished", "never-played"]);
});

it("produces identical output when ranking the same input twice", () => {
  const candidates = [
    { id: "a", seriesId: "show-1", sequenceTags: ["saga"] },
    { id: "b", seriesId: "show-2", sequenceTags: ["saga"] },
    { id: "c", lastPlayedDate: "2026-06-01T12:00:00.000Z" },
    { id: "d" },
  ];
  const context = { recentSeriesIds: ["show-1"] };

  expect(rankPlaybackCandidates(candidates, context)).toEqual(
    rankPlaybackCandidates(candidates, context),
  );
});

it("preserves input order for candidates with fully identical rank keys", () => {
  expect(
    rankPlaybackCandidates([
      { id: "first" },
      { id: "second" },
      { id: "third" },
    ]).map((candidate) => candidate.id),
  ).toEqual(["first", "second", "third"]);
});

it("returns a lossless permutation for a series-sized candidate pool", () => {
  const random = mulberry32(0xc0ffee);
  const candidates = Array.from({ length: 1_000 }, (_, index) =>
    randomCandidate(`item-${index}`, random),
  );

  const ranked = rankPlaybackCandidates(candidates, {
    recentSeriesIds: ["series-1", "series-3"],
  });

  expect(ranked).toHaveLength(candidates.length);
  expect(new Set(ranked.map((candidate) => candidate.id)).size).toEqual(
    candidates.length,
  );
});

it("assigns tuples that form a total order over random candidate pools", () => {
  const random = mulberry32(0x5eed);

  for (let pool = 0; pool < 200; pool += 1) {
    const size = 3 + Math.floor(random() * 23);
    const candidates = Array.from({ length: size }, (_, index) =>
      randomCandidate(`item-${index}`, random),
    );
    const recentSeriesIds = ["series-1", "series-2", "series-3"].filter(
      () => random() < 0.5,
    );

    const tuples = explainPlaybackRanking(candidates, {
      recentSeriesIds,
    }).map((explanation) => explanation.tuple);

    for (const [x, indexX] of tuples.map(
      (tuple, index) => [tuple, index] as const,
    )) {
      for (const y of tuples) {
        // Antisymmetry: cmp(x, y) === -cmp(y, x).
        expect(Math.sign(compareTuple(x, y))).toEqual(
          -Math.sign(compareTuple(y, x)) + 0,
        );

        for (const z of tuples) {
          // Transitivity: x <= y and y <= z implies x <= z.
          if (compareTuple(x, y) <= 0 && compareTuple(y, z) <= 0) {
            expect(compareTuple(x, z)).toBeLessThanOrEqual(0);
          }
        }
      }

      // Output is sorted by its own tuples.
      if (indexX > 0) {
        expect(compareTuple(tuples[indexX - 1], x)).toBeLessThanOrEqual(0);
      }
    }
  }
});

it("explains the ranking with named keys from the real sort path", () => {
  const explanations = explainPlaybackRanking(
    [
      {
        airDate: "1999-05-19T00:00:00.000Z",
        id: "episode-i",
        sequenceTags: ["starwars"],
      },
      {
        airDate: "1977-05-25T00:00:00.000Z",
        id: "episode-iv",
        sequenceTags: ["starwars"],
      },
      { id: "recent-show-episode", seriesId: "show-1" },
    ],
    { recentSeriesIds: ["show-1"] },
  );

  expect(explanations.map((explanation) => explanation.id)).toEqual([
    "episode-iv",
    "episode-i",
    "recent-show-episode",
  ]);

  const head = explanations[0];
  const member = explanations[1];

  expect(head.isUnitHead).toBe(true);
  expect(head.keys).toMatchObject({
    recentSeries: -1,
    resume: 1,
    withinUnitIndex: 0,
  });
  expect(member.isUnitHead).toBe(false);
  // Members share their head's keys and follow via withinUnitIndex.
  expect(member.keys.headOriginalIndex).toEqual(head.keys.headOriginalIndex);
  expect(member.keys.withinUnitIndex).toEqual(1);
  expect(explanations[2].keys.recentSeries).toEqual(1);
});

it("demotes a recently completed movie below a fresh one", () => {
  expect(
    rankPlaybackCandidates(
      [{ id: "just-watched-movie" }, { id: "fresh-movie" }],
      { recentItemIds: ["just-watched-movie"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["fresh-movie", "just-watched-movie"]);
});

it("demotes recently completed items most-recent-last", () => {
  expect(
    rankPlaybackCandidates(
      [{ id: "newest" }, { id: "older" }, { id: "fresh" }],
      { recentItemIds: ["newest", "older"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["fresh", "older", "newest"]);
});

it("demotes a sequence unit when its head was recently completed", () => {
  // Both units are never-played; the unit whose head is in recentItemIds
  // ranks after the fresh unit, and members still follow their head.
  expect(
    rankPlaybackCandidates(
      [
        { id: "recent-head", sequenceTags: ["saga"], seriesId: "show-1" },
        { id: "recent-member", sequenceTags: ["saga"], seriesId: "show-1" },
        { id: "fresh-head", sequenceTags: ["other"], seriesId: "show-2" },
        { id: "fresh-member", sequenceTags: ["other"], seriesId: "show-2" },
      ],
      { recentItemIds: ["recent-head"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["fresh-head", "fresh-member", "recent-head", "recent-member"]);
});

it("ranks identically with and without an empty recent-item history", () => {
  const candidates = [
    { id: "a", seriesId: "show-1", sequenceTags: ["saga"] },
    { id: "b", seriesId: "show-2", sequenceTags: ["saga"] },
    { id: "c", lastPlayedDate: "2026-06-01T12:00:00.000Z" },
    { id: "d" },
  ];
  const context = { recentSeriesIds: ["show-1"] };

  expect(rankPlaybackCandidates(candidates, context)).toEqual(
    rankPlaybackCandidates(candidates, { ...context, recentItemIds: [] }),
  );
});

it("keeps within-unit episode order regardless of item recency", () => {
  // Item recency applies at the unit-head level only; episode order inside
  // a series unit stays deterministic even when a member id is recent.
  expect(
    rankPlaybackCandidates(
      [
        {
          episodeIndex: 2,
          id: "episode-2",
          seasonIndex: 1,
          sequenceTags: ["saga"],
          seriesId: "show-1",
        },
        {
          episodeIndex: 1,
          id: "episode-1",
          seasonIndex: 1,
          sequenceTags: ["saga"],
          seriesId: "show-1",
        },
      ],
      { recentItemIds: ["episode-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["episode-1", "episode-2"]);
});

it("hard-excludes items and series from the ranked result", () => {
  expect(
    rankPlaybackCandidates(
      [
        { id: "excluded-item" },
        { id: "excluded-episode", seriesId: "excluded-show" },
        { id: "eligible" },
      ],
      {
        excludeItemIds: ["excluded-item"],
        excludeSeriesIds: ["excluded-show"],
      },
    ).map((candidate) => candidate.id),
  ).toEqual(["eligible"]);
});

it("returns an empty result when exclusions exhaust the pool", () => {
  expect(
    rankPlaybackCandidates([{ id: "only" }], { excludeItemIds: ["only"] }),
  ).toEqual([]);
});

it("keeps excluded candidates out of sequence grouping", () => {
  // "saga" is shared only through the excluded candidate; once it is
  // dropped before key computation, the tag no longer groups the survivor,
  // so both remaining candidates rank as singletons in input order.
  expect(
    rankPlaybackCandidates(
      [
        { id: "plain" },
        { id: "excluded", sequenceTags: ["saga"] },
        { id: "tagged-survivor", sequenceTags: ["saga"] },
      ],
      { excludeItemIds: ["excluded"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["plain", "tagged-survivor"]);
});

it("explains excluded candidates alongside the ranked entries", () => {
  const explanations = explainPlaybackRanking(
    [{ id: "excluded-item" }, { id: "eligible" }],
    { excludeItemIds: ["excluded-item"] },
  );

  expect(explanations.map(({ excluded, id }) => ({ excluded, id }))).toEqual([
    { excluded: false, id: "eligible" },
    { excluded: true, id: "excluded-item" },
  ]);
  expect(explanations[1].keys).toEqual({});
  expect(explanations[1].tuple).toEqual([]);
  expect(explanations[1].originalIndex).toEqual(0);
});

it("explains item recency with a named recentItem key", () => {
  const explanations = explainPlaybackRanking(
    [{ id: "just-watched" }, { id: "fresh" }],
    { recentItemIds: ["just-watched"] },
  );

  expect(explanations.map((explanation) => explanation.id)).toEqual([
    "fresh",
    "just-watched",
  ]);
  expect(explanations[0].keys.recentItem).toEqual(-1);
  expect(explanations[1].keys.recentItem).toEqual(1);
});

function mulberry32(seed: number): () => number {
  let state = seed;

  return () => {
    state |= 0;
    state = (state + 0x6d2b79f5) | 0;

    let t = Math.imul(state ^ (state >>> 15), 1 | state);

    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;

    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function randomCandidate(id: string, random: () => number): PlaybackCandidate {
  const maybe = <T>(value: T): T | undefined =>
    random() < 0.5 ? value : undefined;

  return {
    airDate: maybe(
      new Date(Date.UTC(2000 + Math.floor(random() * 26), 0, 1)).toISOString(),
    ),
    episodeIndex: maybe(Math.floor(random() * 10)),
    id,
    lastPlayedDate: maybe(
      new Date(Date.UTC(2026, 0, 1 + Math.floor(random() * 150))).toISOString(),
    ),
    playbackPositionTicks: maybe(Math.floor(random() * 100_000_000)),
    played: maybe(random() < 0.5),
    seasonIndex: maybe(Math.floor(random() * 3)),
    sequenceTags: maybe(
      [`tag-${Math.floor(random() * 3)}`].concat(
        random() < 0.2 ? [`tag-${Math.floor(random() * 3)}`] : [],
      ),
    ),
    seriesId: maybe(`series-${Math.floor(random() * 5)}`),
  };
}
