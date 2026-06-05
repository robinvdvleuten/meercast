import { expect, it } from "@jest/globals";

import { rankPlaybackCandidates } from "../PlaybackCandidateRanker";

const active = {
  id: "active",
  seriesId: "show-1",
};

it("prefers unfinished candidates before other ranking criteria", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "different-show", playCount: 0, seriesId: "show-2" },
      {
        id: "unfinished-same-show",
        playbackPositionTicks: 120_000_000,
        playCount: 1,
        seriesId: "show-1",
      },
    ]),
  ).toEqual({
    id: "unfinished-same-show",
    playbackPositionTicks: 120_000_000,
    playCount: 1,
    seriesId: "show-1",
  });
});

it("prefers candidates from a different show over the active episode show", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "same-show", seriesId: "show-1" },
      { id: "different-show", seriesId: "show-2", playCount: 3 },
    ]),
  ).toEqual({ id: "different-show", seriesId: "show-2", playCount: 3 });
});

it("prefers never-played candidates over played candidates", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "played", playCount: 1, seriesId: "show-2" },
      { id: "never-played", playCount: 0, seriesId: "show-3" },
    ]),
  ).toEqual({ id: "never-played", playCount: 0, seriesId: "show-3" });
});

it("prefers least recently played candidates among played candidates", () => {
  expect(
    rankPlaybackCandidates(active, [
      {
        id: "recent",
        lastPlayedDate: "2026-06-01T12:00:00.000Z",
        playCount: 1,
        seriesId: "show-2",
      },
      {
        id: "oldest",
        lastPlayedDate: "2026-01-01T12:00:00.000Z",
        playCount: 1,
        seriesId: "show-3",
      },
    ]),
  ).toEqual({
    id: "oldest",
    lastPlayedDate: "2026-01-01T12:00:00.000Z",
    playCount: 1,
    seriesId: "show-3",
  });
});

it("preserves Jellyfin tag order as the final tie-breaker", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "first", playCount: 0, seriesId: "show-2" },
      { id: "second", playCount: 0, seriesId: "show-3" },
    ]),
  ).toEqual({ id: "first", playCount: 0, seriesId: "show-2" });
});

it("falls back to same-show candidates when no better candidate exists", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "same-show-first", seriesId: "show-1" },
      { id: "same-show-second", seriesId: "show-1" },
    ]),
  ).toEqual({ id: "same-show-first", seriesId: "show-1" });
});

it("does not penalize candidates with missing series id as same-show", () => {
  expect(
    rankPlaybackCandidates(active, [
      { id: "same-show", seriesId: "show-1" },
      { id: "missing-series" },
    ]),
  ).toEqual({ id: "missing-series" });
});

it("returns null when there are no candidates", () => {
  expect(rankPlaybackCandidates(active, [])).toBeNull();
});
