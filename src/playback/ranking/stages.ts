import type { DecoratedCandidate, PlaybackCandidate } from "./context";

/**
 * A rank stage extracts one ascending numeric key from a decorated
 * candidate. The ordered stage arrays below define the ranking policy;
 * adding a future signal (play count, favorites, item recency) means
 * writing one stage function and inserting it into the right array.
 */
export type RankStage = {
  key: (entry: DecoratedCandidate<PlaybackCandidate>) => number;
  name: string;
};

export const resumeStage: RankStage = {
  key: (entry) => entry.resume,
  name: "resume",
};

export const recentItemStage: RankStage = {
  key: (entry) => entry.recentItem,
  name: "recentItem",
};

export const recentSeriesStage: RankStage = {
  key: (entry) => entry.recentSeries,
  name: "recentSeries",
};

export const playHistoryStage: RankStage = {
  key: (entry) => entry.playHistory,
  name: "playHistory",
};

export const continuationStage: RankStage = {
  key: (entry) => entry.continuation,
  name: "continuation",
};

export const sequenceGroupStage: RankStage = {
  key: (entry) => entry.sequenceGroup,
  name: "sequenceGroup",
};

export const sequenceSeriesStage: RankStage = {
  key: (entry) => entry.sequenceSeries,
  name: "sequenceSeries",
};

export const seasonStage: RankStage = {
  key: (entry) => entry.season,
  name: "season",
};

export const episodeStage: RankStage = {
  key: (entry) => entry.episode,
  name: "episode",
};

export const airDateStage: RankStage = {
  key: (entry) => entry.airDate,
  name: "airDate",
};

export const originalIndexStage: RankStage = {
  key: (entry) => entry.index,
  name: "originalIndex",
};

/**
 * Orders members inside one sequence unit: play history before continuation
 * (resume the series you are actively watching), then episode order.
 * The first member under this order is the unit head — the item that would
 * actually play if the unit wins.
 */
export const WITHIN_UNIT_STAGES: readonly RankStage[] = [
  playHistoryStage,
  continuationStage,
  sequenceSeriesStage,
  seasonStage,
  episodeStage,
  airDateStage,
  originalIndexStage,
];

/**
 * Orders units against each other by their head's keys: recent-item
 * variety first (a just-played movie or a unit whose head just played is
 * demoted most-recent-last), then recent-series variety, then play
 * history, then sequence/episode order.
 */
export const UNIT_HEAD_STAGES: readonly RankStage[] = [
  recentItemStage,
  recentSeriesStage,
  playHistoryStage,
  sequenceGroupStage,
  sequenceSeriesStage,
  seasonStage,
  episodeStage,
  airDateStage,
  originalIndexStage,
];

export function buildStageTuple<TCandidate extends PlaybackCandidate>(
  stages: readonly RankStage[],
  entry: DecoratedCandidate<TCandidate>,
): number[] {
  return stages.map((stage) => stage.key(entry));
}
