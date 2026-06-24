export type PlaybackCandidate = {
  airDate?: string | null;
  episodeIndex?: number | null;
  id: string;
  lastPlayedDate?: string | null;
  playbackPositionTicks?: number | null;
  seasonIndex?: number | null;
  seriesId?: string | null;
  sequenceTags?: string[] | null;
};

export type PlaybackQueueContext = {
  recentSeriesIds?: readonly string[] | null;
};

export const RECENT_SERIES_HISTORY_LIMIT = 5;

function isUnfinished(candidate: PlaybackCandidate): boolean {
  return (candidate.playbackPositionTicks ?? 0) > 0;
}

/**
 * Soft-demotion rank for a candidate's series based on recent playback.
 *
 * Series that were not played recently rank lowest (-1) so they sort first.
 * Recently played series rank higher the more recently they played, so the
 * most recent series sorts last. Nothing is ever fully excluded, which keeps
 * playback flowing even when the library has fewer series than the window.
 */
function recentSeriesRank(
  seriesId: string | null | undefined,
  recentSeriesIds: readonly string[],
): number {
  if (!seriesId) {
    return -1;
  }

  const index = recentSeriesIds.indexOf(seriesId);

  return index === -1 ? -1 : recentSeriesIds.length - index;
}

/**
 * Prepends `seriesId` to the recent-series history, de-duplicating and capping
 * at `limit`. Most-recent-first ordering. Returns a new array.
 */
export function pushRecentSeries(
  history: readonly string[] | null | undefined,
  seriesId: string | null | undefined,
  limit: number = RECENT_SERIES_HISTORY_LIMIT,
): string[] {
  const existing = history ?? [];

  if (!seriesId) {
    return existing.slice(0, limit);
  }

  return [seriesId, ...existing.filter((id) => id !== seriesId)].slice(
    0,
    limit,
  );
}

function parseDate(value?: string | null): number | null {
  if (!value) {
    return null;
  }

  const timestamp = Date.parse(value);

  return Number.isNaN(timestamp) ? null : timestamp;
}

type IndexedCandidate<TCandidate extends PlaybackCandidate> = {
  candidate: TCandidate;
  index: number;
};

type CandidateRank = {
  airDate: number;
  continuation: number;
  episode: number;
  originalIndex: number;
  playHistory: number;
  recentSeries: number;
  season: number;
  sequenceGroup: number;
  sequenceSeries: number;
  sequenceTag: string | null;
  unfinished: boolean;
};

type RankedCandidate<TCandidate extends PlaybackCandidate> =
  IndexedCandidate<TCandidate> & {
    rank: CandidateRank;
  };

type SequenceSeriesGroup = {
  firstAirDate: number;
  firstIndex: number;
  key: string;
  tagGroup: number;
};

function rankDate(
  value?: string | null,
  fallback: number = Number.MAX_SAFE_INTEGER,
): number {
  return parseDate(value) ?? fallback;
}

function rankNumber(value?: number | null): number {
  return value ?? Number.MAX_SAFE_INTEGER;
}

function compareNumbers(left: number, right: number): number {
  return left === right ? 0 : left - right;
}

function compareTuple(
  left: readonly number[],
  right: readonly number[],
): number {
  for (let index = 0; index < left.length; index += 1) {
    const order = compareNumbers(left[index], right[index]);

    if (order !== 0) {
      return order;
    }
  }

  return 0;
}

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
function sharedSequenceTag(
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

function sequenceSeriesRankMap<TCandidate extends PlaybackCandidate>(
  indexedCandidates: IndexedCandidate<TCandidate>[],
  sharedTagFirstIndexes: Map<string, number>,
): Map<string, number> {
  const groups = new Map<string, SequenceSeriesGroup>();

  for (const { candidate, index } of indexedCandidates) {
    const sequenceTag = sharedSequenceTag(
      candidate,
      index,
      sharedTagFirstIndexes,
    );
    const key = sequenceSeriesKey(candidate, index, sequenceTag);

    if (!key || !sequenceTag) {
      continue;
    }

    const current = groups.get(key);
    const firstAirDate = Math.min(
      current?.firstAirDate ?? Number.MAX_SAFE_INTEGER,
      rankDate(candidate.airDate),
    );

    groups.set(key, {
      firstAirDate,
      firstIndex: Math.min(current?.firstIndex ?? index, index),
      key,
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

function recentSeriesContinuationRank(
  candidate: PlaybackCandidate,
  recentSeriesIds: readonly string[],
): number {
  if (!candidate.seriesId) {
    return Number.MAX_SAFE_INTEGER;
  }

  const index = recentSeriesIds.indexOf(candidate.seriesId);

  return index === -1 ? Number.MAX_SAFE_INTEGER : index;
}

function playHistoryRank(candidate: PlaybackCandidate): number {
  return rankDate(candidate.lastPlayedDate, Number.NEGATIVE_INFINITY);
}

function decorateCandidates<TCandidate extends PlaybackCandidate>(
  indexedCandidates: IndexedCandidate<TCandidate>[],
  recentSeriesIds: readonly string[],
): RankedCandidate<TCandidate>[] {
  const sharedTagFirstIndexes = sharedTagFirstIndexMap(indexedCandidates);
  const sequenceSeriesRanks = sequenceSeriesRankMap(
    indexedCandidates,
    sharedTagFirstIndexes,
  );

  return indexedCandidates.map(({ candidate, index }) => {
    const sequenceTag = sharedSequenceTag(
      candidate,
      index,
      sharedTagFirstIndexes,
    );
    const sequenceKey = sequenceSeriesKey(candidate, index, sequenceTag);

    return {
      candidate,
      index,
      rank: {
        airDate: rankDate(candidate.airDate),
        continuation: recentSeriesContinuationRank(candidate, recentSeriesIds),
        episode: rankNumber(candidate.episodeIndex),
        originalIndex: index,
        playHistory: playHistoryRank(candidate),
        recentSeries: recentSeriesRank(candidate.seriesId, recentSeriesIds),
        season: rankNumber(candidate.seasonIndex),
        sequenceGroup: sequenceTag
          ? (sharedTagFirstIndexes.get(sequenceTag) ?? index)
          : index,
        sequenceSeries: sequenceKey
          ? (sequenceSeriesRanks.get(sequenceKey) ?? index)
          : index,
        sequenceTag,
        unfinished: isUnfinished(candidate),
      },
    };
  });
}

function sameSequenceRule<TCandidate extends PlaybackCandidate>(
  left: RankedCandidate<TCandidate>,
  right: RankedCandidate<TCandidate>,
): number {
  const leftTag = left.rank.sequenceTag;
  const rightTag = right.rank.sequenceTag;

  if (!leftTag || leftTag !== rightTag) {
    return 0;
  }

  return (
    compareNumbers(left.rank.playHistory, right.rank.playHistory) ||
    compareNumbers(left.rank.continuation, right.rank.continuation)
  );
}

function compareRankedCandidates<TCandidate extends PlaybackCandidate>(
  left: RankedCandidate<TCandidate>,
  right: RankedCandidate<TCandidate>,
): number {
  if (left.rank.unfinished !== right.rank.unfinished) {
    return left.rank.unfinished ? -1 : 1;
  }

  return (
    sameSequenceRule(left, right) ||
    compareNumbers(left.rank.recentSeries, right.rank.recentSeries) ||
    compareNumbers(left.rank.playHistory, right.rank.playHistory) ||
    compareTuple(
      [
        left.rank.sequenceGroup,
        left.rank.sequenceSeries,
        left.rank.season,
        left.rank.episode,
        left.rank.airDate,
        left.rank.originalIndex,
      ],
      [
        right.rank.sequenceGroup,
        right.rank.sequenceSeries,
        right.rank.season,
        right.rank.episode,
        right.rank.airDate,
        right.rank.originalIndex,
      ],
    )
  );
}

/**
 * Ranks playback candidates best-first using a decorate-sort-undecorate pass.
 * Each candidate is normalized into stable rank keys once, then the comparator
 * applies the policy in priority order:
 *
 *   1. Unfinished items first, so you always resume where you left off.
 *   2. Within a shared sequence tag, apply play history before continuation.
 *   3. Recently played series demoted (see `recentSeriesRank`) for variety.
 *   4. Never-played items before played ones, then least-recently-played first.
 *   5. Sequence grouping by tag, series start date, and episode order.
 *   6. Original Jellyfin order as the stable final tiebreaker.
 */
export function rankPlaybackCandidates<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): TCandidate[] {
  const indexedCandidates = candidates.map((candidate, index) => ({
    candidate,
    index,
  }));
  const recentSeriesIds = context.recentSeriesIds ?? [];

  return decorateCandidates(indexedCandidates, recentSeriesIds)
    .sort(compareRankedCandidates)
    .map(({ candidate }) => candidate);
}
