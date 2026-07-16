import {
  compareTuple,
  NEVER_PLAYED,
  NO_CONTINUATION,
  NOT_RECENT,
  rankDate,
  rankNumber,
} from "./keys";

export type PlaybackCandidate = {
  airDate?: string | null;
  episodeIndex?: number | null;
  id: string;
  lastPlayedDate?: string | null;
  playbackPositionTicks?: number | null;
  /** Jellyfin `UserData.Played`; a played item never counts as resumable. */
  played?: boolean | null;
  seasonIndex?: number | null;
  seriesId?: string | null;
  sequenceTags?: string[] | null;
};

export type PlaybackQueueContext = {
  /** Hard-excluded item ids: never ranked, never returned. */
  excludeItemIds?: readonly string[] | null;
  /** Hard-excluded series ids: no candidate of that series is ranked. */
  excludeSeriesIds?: readonly string[] | null;
  /** Recently completed item ids, most-recent-first: soft demotion only. */
  recentItemIds?: readonly string[] | null;
  /** Recently completed series ids, most-recent-first: soft demotion only. */
  recentSeriesIds?: readonly string[] | null;
};

/**
 * A candidate decorated with its normalized rank keys, computed once per
 * ranking pass. All keys are ascending numbers (see `keys.ts` sentinels).
 */
export type DecoratedCandidate<TCandidate extends PlaybackCandidate> = {
  airDate: number;
  candidate: TCandidate;
  continuation: number;
  episode: number;
  index: number;
  playHistory: number;
  recentItem: number;
  recentSeries: number;
  resume: number;
  season: number;
  sequenceGroup: number;
  sequenceSeries: number;
  sequenceTag: string | null;
};

type IndexedCandidate<TCandidate extends PlaybackCandidate> = {
  candidate: TCandidate;
  index: number;
};

type SequenceSeriesGroup = {
  firstAirDate: number;
  firstIndex: number;
  key: string;
  tagGroup: number;
};

/**
 * Splits candidates into the eligible set and the hard-excluded set before
 * any rank keys are computed. Exclusion runs first so excluded candidates
 * cannot influence sequence grouping, tag-group order, or original-index
 * tiebreaks — matching the previous pre-ranking filter in the client.
 */
export function partitionPlaybackCandidates<
  TCandidate extends PlaybackCandidate,
>(
  candidates: TCandidate[],
  { excludeItemIds, excludeSeriesIds }: PlaybackQueueContext = {},
): { eligible: TCandidate[]; excluded: TCandidate[] } {
  const excludedItemIds = new Set(excludeItemIds ?? []);
  const excludedSeriesIds = new Set(excludeSeriesIds ?? []);
  const eligible: TCandidate[] = [];
  const excluded: TCandidate[] = [];

  for (const candidate of candidates) {
    const isExcluded =
      excludedItemIds.has(candidate.id) ||
      (candidate.seriesId ? excludedSeriesIds.has(candidate.seriesId) : false);

    (isExcluded ? excluded : eligible).push(candidate);
  }

  return { eligible, excluded };
}

/**
 * A resumable candidate has real playback progress and is not marked played;
 * Jellyfin can leave residual position ticks on fully watched items.
 */
function isResumable(candidate: PlaybackCandidate): boolean {
  return (
    (candidate.playbackPositionTicks ?? 0) > 0 && candidate.played !== true
  );
}

/**
 * Soft-demotion rank for an id (series or item) based on recent playback.
 *
 * Ids that were not played recently rank lowest (`NOT_RECENT`) so they
 * sort first. Recently played ids rank higher the more recently they
 * played, so the most recent one sorts last. Nothing is ever fully
 * excluded, which keeps playback flowing even when the library has fewer
 * candidates than the window.
 *
 * The series variant reads `candidate.seriesId` against `recentSeriesIds`;
 * candidates without a series id (movies) are never demoted by it. The item
 * variant reads `candidate.id` against `recentItemIds`, which is what
 * demotes just-played movies and standalone videos.
 */
function recencyRank(
  id: string | null | undefined,
  recentIds: readonly string[],
): number {
  if (!id) {
    return NOT_RECENT;
  }

  const index = recentIds.indexOf(id);

  return index === NOT_RECENT ? NOT_RECENT : recentIds.length - index;
}

/**
 * Continuation rank: the position of the candidate's series in the recent
 * history (0 = most recent). Used within a sequence unit so the series the
 * user is actively watching keeps playing before its sequence siblings.
 */
function continuationRank(
  candidate: PlaybackCandidate,
  recentSeriesIds: readonly string[],
): number {
  if (!candidate.seriesId) {
    return NO_CONTINUATION;
  }

  const index = recentSeriesIds.indexOf(candidate.seriesId);

  return index === -1 ? NO_CONTINUATION : index;
}

function playHistoryRank(candidate: PlaybackCandidate): number {
  return rankDate(candidate.lastPlayedDate, NEVER_PLAYED);
}

/**
 * Maps each sequence tag that is shared by more than one candidate to the
 * earliest original index where it occurs. Tags carried by a single
 * candidate impose no ordering and are ignored.
 */
function sharedTagFirstIndexMap<TCandidate extends PlaybackCandidate>(
  indexedCandidates: IndexedCandidate<TCandidate>[],
): Map<string, number> {
  const tagCounts = new Map<string, number>();
  const tagFirstIndexes = new Map<string, number>();

  for (const { candidate, index } of indexedCandidates) {
    for (const tag of candidate.sequenceTags ?? []) {
      tagCounts.set(tag, (tagCounts.get(tag) ?? 0) + 1);
      tagFirstIndexes.set(
        tag,
        Math.min(tagFirstIndexes.get(tag) ?? index, index),
      );
    }
  }

  return new Map(
    [...tagFirstIndexes].filter(([tag]) => (tagCounts.get(tag) ?? 0) > 1),
  );
}

/**
 * Picks the sequence tag that governs a candidate when it carries more than
 * one. The winner is the tag whose group appears earliest in the original
 * order, breaking ties alphabetically for deterministic rank keys.
 */
function governingSequenceTag(
  candidate: PlaybackCandidate,
  candidateIndex: number,
  sharedTagFirstIndexes: Map<string, number>,
): string | null {
  return (
    (candidate.sequenceTags ?? [])
      .filter((tag) => sharedTagFirstIndexes.has(tag))
      .sort((left, right) => {
        const leftIndex = sharedTagFirstIndexes.get(left) ?? candidateIndex;
        const rightIndex = sharedTagFirstIndexes.get(right) ?? candidateIndex;

        return leftIndex === rightIndex
          ? left.localeCompare(right)
          : leftIndex - rightIndex;
      })[0] ?? null
  );
}

function sequenceSeriesKey(
  candidate: PlaybackCandidate,
  index: number,
  sequenceTag: string | null,
): string | null {
  if (!sequenceTag) {
    return null;
  }

  return candidate.seriesId
    ? `${sequenceTag}\0series\0${candidate.seriesId}`
    : `${sequenceTag}\0item\0${candidate.id || index}`;
}

/**
 * Orders the series inside each sequence tag: tag position first, then the
 * series' earliest air date, then earliest original index. This is what
 * makes crossover sequences play their series in chronological order.
 */
function sequenceSeriesRankMap(
  entries: {
    airDate: number;
    index: number;
    sequenceKey: string | null;
    sequenceTag: string | null;
  }[],
  sharedTagFirstIndexes: Map<string, number>,
): Map<string, number> {
  const groups = new Map<string, SequenceSeriesGroup>();

  for (const { airDate, index, sequenceKey, sequenceTag } of entries) {
    if (!sequenceKey || !sequenceTag) {
      continue;
    }

    const current = groups.get(sequenceKey);

    groups.set(sequenceKey, {
      firstAirDate: Math.min(
        current?.firstAirDate ?? Number.MAX_SAFE_INTEGER,
        airDate,
      ),
      firstIndex: Math.min(current?.firstIndex ?? index, index),
      key: sequenceKey,
      tagGroup: sharedTagFirstIndexes.get(sequenceTag) ?? index,
    });
  }

  return new Map(
    [...groups.values()]
      .sort((left, right) =>
        compareTuple(
          [left.tagGroup, left.firstAirDate, left.firstIndex],
          [right.tagGroup, right.firstAirDate, right.firstIndex],
        ),
      )
      .map((group, index) => [group.key, index]),
  );
}

/**
 * Single decoration pass: every rank key (parsed dates, governing tag,
 * sequence-series rank, recency ranks) is computed exactly once per
 * candidate before sorting.
 */
export function buildRankingEntries<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  { recentItemIds, recentSeriesIds }: PlaybackQueueContext = {},
): DecoratedCandidate<TCandidate>[] {
  const recentItems = recentItemIds ?? [];
  const recentSeries = recentSeriesIds ?? [];
  const indexedCandidates = candidates.map((candidate, index) => ({
    candidate,
    index,
  }));
  const sharedTagFirstIndexes = sharedTagFirstIndexMap(indexedCandidates);

  const partialEntries = indexedCandidates.map(({ candidate, index }) => {
    const sequenceTag = governingSequenceTag(
      candidate,
      index,
      sharedTagFirstIndexes,
    );

    return {
      airDate: rankDate(candidate.airDate),
      candidate,
      index,
      sequenceKey: sequenceSeriesKey(candidate, index, sequenceTag),
      sequenceTag,
    };
  });

  const sequenceSeriesRanks = sequenceSeriesRankMap(
    partialEntries,
    sharedTagFirstIndexes,
  );

  return partialEntries.map(
    ({ airDate, candidate, index, sequenceKey, sequenceTag }) => ({
      airDate,
      candidate,
      continuation: continuationRank(candidate, recentSeries),
      episode: rankNumber(candidate.episodeIndex),
      index,
      playHistory: playHistoryRank(candidate),
      recentItem: recencyRank(candidate.id, recentItems),
      recentSeries: recencyRank(candidate.seriesId, recentSeries),
      resume: isResumable(candidate) ? 0 : 1,
      season: rankNumber(candidate.seasonIndex),
      sequenceGroup: sequenceTag
        ? (sharedTagFirstIndexes.get(sequenceTag) ?? index)
        : index,
      sequenceSeries: sequenceKey
        ? (sequenceSeriesRanks.get(sequenceKey) ?? index)
        : index,
      sequenceTag,
    }),
  );
}
