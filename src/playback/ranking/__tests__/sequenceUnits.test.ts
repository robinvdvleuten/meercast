import { expect, it } from "@jest/globals";

import { buildRankingEntries } from "../context";
import { buildSequenceUnitPlacements } from "../sequenceUnits";

function placementsById(
  candidates: Parameters<typeof buildRankingEntries>[0],
  recentSeriesIds: readonly string[] = [],
) {
  const entries = buildRankingEntries(candidates, { recentSeriesIds });
  const placements = buildSequenceUnitPlacements(entries);

  return new Map(
    entries.map((entry) => {
      const placement = placements.get(entry.index);

      return [
        entry.candidate.id,
        {
          headId: placement?.head.candidate.id,
          withinUnitIndex: placement?.withinUnitIndex,
        },
      ];
    }),
  );
}

it("selects a never-played member as unit head over a played one", () => {
  const placements = placementsById([
    {
      id: "played",
      lastPlayedDate: "2026-06-01T12:00:00.000Z",
      sequenceTags: ["saga"],
      seriesId: "show-1",
    },
    { id: "never-played", sequenceTags: ["saga"], seriesId: "show-2" },
  ]);

  expect(placements.get("played")).toEqual({
    headId: "never-played",
    withinUnitIndex: 1,
  });
  expect(placements.get("never-played")).toEqual({
    headId: "never-played",
    withinUnitIndex: 0,
  });
});

it("breaks head ties by continuation of the most recently watched series", () => {
  const placements = placementsById(
    [
      { id: "other-show", sequenceTags: ["saga"], seriesId: "show-2" },
      { id: "current-show", sequenceTags: ["saga"], seriesId: "show-1" },
    ],
    ["show-1"],
  );

  expect(placements.get("current-show")?.headId).toEqual("current-show");
  expect(placements.get("other-show")?.withinUnitIndex).toEqual(1);
});

it("places candidates without a shared tag in singleton units", () => {
  const placements = placementsById([
    { id: "movie" },
    { id: "unshared-tag", sequenceTags: ["only-here"] },
  ]);

  expect(placements.get("movie")).toEqual({
    headId: "movie",
    withinUnitIndex: 0,
  });
  expect(placements.get("unshared-tag")).toEqual({
    headId: "unshared-tag",
    withinUnitIndex: 0,
  });
});

it("governs multi-tag candidates by the tag whose group appears earliest", () => {
  const placements = placementsById([
    { id: "late-first", sequenceTags: ["late"] },
    { id: "early-first", sequenceTags: ["early"] },
    { id: "early-second", sequenceTags: ["early"] },
    // Carries both tags; "early" first appears at index 1 vs "late" at 0,
    // so "late" governs and this joins late-first's unit.
    { id: "both-tags", sequenceTags: ["early", "late"] },
  ]);

  expect(placements.get("both-tags")?.headId).toEqual("late-first");
  expect(placements.get("early-second")?.headId).toEqual("early-first");
});

it("orders unit members by episode order when history ties", () => {
  const placements = placementsById([
    {
      airDate: "2026-01-08T00:00:00.000Z",
      episodeIndex: 2,
      id: "episode-2",
      seasonIndex: 1,
      sequenceTags: ["saga"],
      seriesId: "show-1",
    },
    {
      airDate: "2026-01-01T00:00:00.000Z",
      episodeIndex: 1,
      id: "episode-1",
      seasonIndex: 1,
      sequenceTags: ["saga"],
      seriesId: "show-1",
    },
  ]);

  expect(placements.get("episode-1")).toEqual({
    headId: "episode-1",
    withinUnitIndex: 0,
  });
  expect(placements.get("episode-2")?.withinUnitIndex).toEqual(1);
});
