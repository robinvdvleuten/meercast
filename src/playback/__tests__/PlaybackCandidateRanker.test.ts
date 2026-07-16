import { expect, it } from "@jest/globals";

import {
  pushRecentItem,
  pushRecentSeries,
  rankPlaybackCandidates,
  RECENT_ITEM_HISTORY_LIMIT,
  RECENT_SERIES_HISTORY_LIMIT,
} from "../PlaybackCandidateRanker";

it("prefers unfinished candidates before every other ranking criterion", () => {
  expect(
    rankPlaybackCandidates(
      [
        {
          id: "different-show-never-played",
          seriesId: "show-2",
        },
        {
          id: "unfinished-same-show-played",
          lastPlayedDate: "2026-06-01T12:00:00.000Z",
          playbackPositionTicks: 120_000_000,
          seriesId: "show-1",
        },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["unfinished-same-show-played", "different-show-never-played"]);
});

it("demotes recently played series candidates but keeps them as fallback", () => {
  expect(
    rankPlaybackCandidates(
      [
        { id: "same-show", seriesId: "show-1" },
        { id: "different-show", seriesId: "show-2" },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["different-show", "same-show"]);
});

it("continues a recent series before starting another series in the same sequence", () => {
  expect(
    rankPlaybackCandidates(
      [
        {
          airDate: "2026-01-01T00:00:00.000Z",
          id: "other-show-first-episode",
          sequenceTags: ["shared-sequence"],
          seriesId: "show-2",
        },
        {
          airDate: "2026-01-01T00:00:00.000Z",
          id: "current-show-next-episode",
          sequenceTags: ["shared-sequence"],
          seriesId: "show-1",
        },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["current-show-next-episode", "other-show-first-episode"]);
});

it("does not replay a watched same-sequence episode before an unwatched one", () => {
  expect(
    rankPlaybackCandidates(
      [
        {
          id: "other-show-first-episode",
          sequenceTags: ["shared-sequence"],
          seriesId: "show-2",
        },
        {
          id: "current-show-old-episode",
          lastPlayedDate: "2026-06-01T12:00:00.000Z",
          sequenceTags: ["shared-sequence"],
          seriesId: "show-1",
        },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["other-show-first-episode", "current-show-old-episode"]);
});

it("still demotes a recent series when candidates are in different sequences", () => {
  expect(
    rankPlaybackCandidates(
      [
        {
          id: "current-show-next-episode",
          sequenceTags: ["sequence-a"],
          seriesId: "show-1",
        },
        {
          id: "other-show-first-episode",
          sequenceTags: ["sequence-b"],
          seriesId: "show-2",
        },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["other-show-first-episode", "current-show-next-episode"]);
});

it("orders recently played series by recency with the most recent last", () => {
  expect(
    rankPlaybackCandidates(
      [
        { id: "show-a", seriesId: "show-1" },
        { id: "show-b", seriesId: "show-2" },
        { id: "show-c", seriesId: "show-3" },
      ],
      // show-2 is the most recent, show-1 the least recent of the two listed.
      { recentSeriesIds: ["show-2", "show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["show-c", "show-a", "show-b"]);
});

it("breaks the A, B, A, B cycle into A, B, C by demoting recent series", () => {
  // After playing A then B, both are recent; the next pick should be C.
  expect(
    rankPlaybackCandidates(
      [
        { id: "a-next", seriesId: "show-a" },
        { id: "b-next", seriesId: "show-b" },
        { id: "c-next", seriesId: "show-c" },
      ],
      { recentSeriesIds: ["show-b", "show-a"] },
    ).map((candidate) => candidate.id)[0],
  ).toEqual("c-next");
});

it("never fully blocks a series when every candidate played recently", () => {
  // Small library: only two series exist and both are in the history.
  expect(
    rankPlaybackCandidates(
      [
        { id: "show-a", seriesId: "show-1" },
        { id: "show-b", seriesId: "show-2" },
      ],
      { recentSeriesIds: ["show-2", "show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["show-a", "show-b"]);
});

it("does not demote candidates with missing series id", () => {
  expect(
    rankPlaybackCandidates(
      [{ id: "same-show", seriesId: "show-1" }, { id: "missing-series" }],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual(["missing-series", "same-show"]);
});

it("prefers missing or unparseable last played dates as never played", () => {
  expect(
    rankPlaybackCandidates([
      { id: "played", lastPlayedDate: "2026-06-01T12:00:00.000Z" },
      { id: "unparseable", lastPlayedDate: "not-a-date" },
      { id: "missing" },
    ]).map((candidate) => candidate.id),
  ).toEqual(["unparseable", "missing", "played"]);
});

it("prefers least recently played candidates among played candidates", () => {
  expect(
    rankPlaybackCandidates([
      { id: "recent", lastPlayedDate: "2026-06-01T12:00:00.000Z" },
      { id: "oldest", lastPlayedDate: "2026-01-01T12:00:00.000Z" },
    ]).map((candidate) => candidate.id),
  ).toEqual(["oldest", "recent"]);
});

it("orders shared sequence tags by group and air date", () => {
  expect(
    rankPlaybackCandidates([
      {
        airDate: "1977-05-25T00:00:00.000Z",
        id: "episode-iv",
        sequenceTags: ["starwars"],
      },
      {
        airDate: "1999-05-19T00:00:00.000Z",
        id: "episode-i",
        sequenceTags: ["starwars"],
      },
      {
        airDate: "2002-05-16T00:00:00.000Z",
        id: "episode-ii",
        sequenceTags: ["starwars"],
      },
    ]).map((candidate) => candidate.id),
  ).toEqual(["episode-iv", "episode-i", "episode-ii"]);
});

it("orders same-sequence series by first air date then episode order", () => {
  expect(
    rankPlaybackCandidates([
      {
        airDate: "2026-01-08T00:00:00.000Z",
        episodeIndex: 2,
        id: "earlier-show-episode-2",
        seasonIndex: 1,
        sequenceTags: ["shared-sequence"],
        seriesId: "show-1",
      },
      {
        airDate: "2027-01-01T00:00:00.000Z",
        episodeIndex: 1,
        id: "later-show-episode-1",
        seasonIndex: 1,
        sequenceTags: ["shared-sequence"],
        seriesId: "show-2",
      },
      {
        airDate: "2026-01-01T00:00:00.000Z",
        episodeIndex: 1,
        id: "earlier-show-episode-1",
        seasonIndex: 1,
        sequenceTags: ["shared-sequence"],
        seriesId: "show-1",
      },
    ]).map((candidate) => candidate.id),
  ).toEqual([
    "earlier-show-episode-1",
    "earlier-show-episode-2",
    "later-show-episode-1",
  ]);
});

it("keeps recency ahead of shared sequence date", () => {
  expect(
    rankPlaybackCandidates([
      {
        airDate: "1977-05-25T00:00:00.000Z",
        id: "recent-episode-iv",
        lastPlayedDate: "2026-06-01T12:00:00.000Z",
        sequenceTags: ["starwars"],
      },
      {
        airDate: "1999-05-19T00:00:00.000Z",
        id: "old-episode-i",
        lastPlayedDate: "2026-01-01T12:00:00.000Z",
        sequenceTags: ["starwars"],
      },
    ]).map((candidate) => candidate.id),
  ).toEqual(["old-episode-i", "recent-episode-iv"]);
});

it("preserves Jellyfin tag order as the final tie-breaker", () => {
  expect(
    rankPlaybackCandidates([
      { id: "first", seriesId: "show-2" },
      { id: "second", seriesId: "show-3" },
    ]).map((candidate) => candidate.id),
  ).toEqual(["first", "second"]);
});

it("covers the full ranking policy in one mixed list", () => {
  expect(
    rankPlaybackCandidates(
      [
        {
          airDate: "1999-05-19T00:00:00.000Z",
          id: "episode-i-never-played",
          sequenceTags: ["starwars"],
          seriesId: "movie-series",
        },
        {
          id: "same-show-never-played",
          seriesId: "show-1",
        },
        {
          id: "recently-played",
          lastPlayedDate: "2026-06-01T12:00:00.000Z",
          seriesId: "show-2",
        },
        {
          airDate: "1977-05-25T00:00:00.000Z",
          id: "episode-iv-never-played",
          sequenceTags: ["starwars"],
          seriesId: "movie-series",
        },
        {
          id: "unfinished-same-show",
          lastPlayedDate: "2026-05-01T12:00:00.000Z",
          playbackPositionTicks: 90_000_000,
          seriesId: "show-1",
        },
        {
          id: "old-played",
          lastPlayedDate: "2026-01-01T12:00:00.000Z",
          seriesId: "show-3",
        },
      ],
      { recentSeriesIds: ["show-1"] },
    ).map((candidate) => candidate.id),
  ).toEqual([
    "unfinished-same-show",
    "episode-iv-never-played",
    "episode-i-never-played",
    "old-played",
    "recently-played",
    "same-show-never-played",
  ]);
});

it("returns an empty list when there are no candidates", () => {
  expect(rankPlaybackCandidates([])).toEqual([]);
});

it("pushRecentSeries prepends the series most-recent-first", () => {
  expect(pushRecentSeries(["show-1"], "show-2")).toEqual(["show-2", "show-1"]);
});

it("pushRecentSeries moves an existing series to the front without duplicating", () => {
  expect(pushRecentSeries(["show-2", "show-1"], "show-1")).toEqual([
    "show-1",
    "show-2",
  ]);
});

it("pushRecentSeries caps the history at the window limit", () => {
  const history = Array.from(
    { length: RECENT_SERIES_HISTORY_LIMIT },
    (_, index) => `show-${index}`,
  );

  const next = pushRecentSeries(history, "newest");

  expect(next).toHaveLength(RECENT_SERIES_HISTORY_LIMIT);
  expect(next[0]).toEqual("newest");
  expect(next).not.toContain(`show-${RECENT_SERIES_HISTORY_LIMIT - 1}`);
});

it("pushRecentSeries leaves history unchanged for a missing series id", () => {
  expect(pushRecentSeries(["show-1"], null)).toEqual(["show-1"]);
  expect(pushRecentSeries(null, null)).toEqual([]);
});

it("pushRecentItem prepends the item most-recent-first", () => {
  expect(pushRecentItem(["item-1"], "item-2")).toEqual(["item-2", "item-1"]);
});

it("pushRecentItem moves an existing item to the front without duplicating", () => {
  expect(pushRecentItem(["item-2", "item-1"], "item-1")).toEqual([
    "item-1",
    "item-2",
  ]);
});

it("pushRecentItem caps the history at the item window limit", () => {
  const history = Array.from(
    { length: RECENT_ITEM_HISTORY_LIMIT },
    (_, index) => `item-${index}`,
  );

  const next = pushRecentItem(history, "newest");

  expect(next).toHaveLength(RECENT_ITEM_HISTORY_LIMIT);
  expect(next[0]).toEqual("newest");
  expect(next).not.toContain(`item-${RECENT_ITEM_HISTORY_LIMIT - 1}`);
});

it("pushRecentItem leaves history unchanged for a missing item id", () => {
  expect(pushRecentItem(["item-1"], null)).toEqual(["item-1"]);
  expect(pushRecentItem(null, null)).toEqual([]);
});
