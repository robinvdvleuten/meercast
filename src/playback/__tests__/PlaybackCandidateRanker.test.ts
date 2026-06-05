import { expect, it } from "@jest/globals";

import { rankPlaybackCandidates } from "../PlaybackCandidateRanker";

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
      { excludedSeriesId: "show-1" },
    ).map((candidate) => candidate.id),
  ).toEqual(["unfinished-same-show-played", "different-show-never-played"]);
});

it("penalizes excluded series candidates but keeps them as fallback", () => {
  expect(
    rankPlaybackCandidates(
      [
        { id: "same-show", seriesId: "show-1" },
        { id: "different-show", seriesId: "show-2" },
      ],
      { excludedSeriesId: "show-1" },
    ).map((candidate) => candidate.id),
  ).toEqual(["different-show", "same-show"]);
});

it("does not penalize candidates with missing series id as excluded", () => {
  expect(
    rankPlaybackCandidates(
      [{ id: "same-show", seriesId: "show-1" }, { id: "missing-series" }],
      { excludedSeriesId: "show-1" },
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
      { excludedSeriesId: "show-1" },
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
