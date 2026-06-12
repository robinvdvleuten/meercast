export type PlaybackCandidate = {
  airDate?: string | null;
  id: string;
  lastPlayedDate?: string | null;
  playbackPositionTicks?: number | null;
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

/**
 * Builds a map from a candidate's original index to its sequence rank.
 *
 * Candidates that share a `sequenceTag` (e.g. the films in a saga) should play
 * back-to-back in story order rather than scattered through the queue. This
 * groups such candidates together, anchors each group at the earliest original
 * position of any of its members, and renumbers everything into a single linear
 * order the main sort can use as a tiebreaker.
 *
 * A tag only forms a sequence when more than one candidate carries it; a tag
 * unique to a single candidate is ignored so lone items keep their natural spot.
 */
function sequenceRankMap<TCandidate extends PlaybackCandidate>(
  indexedCandidates: {
    candidate: TCandidate;
    index: number;
  }[],
): Map<number, number> {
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

  // Keep only tags carried by two or more candidates — those are the real
  // sequences. Each maps to the earliest original index, which anchors the group.
  const sharedTagFirstIndexes = new Map(
    [...tagFirstIndexes].filter(([tag]) => (tagCounts.get(tag) ?? 0) > 1),
  );

  const sortedBySequence = [...indexedCandidates].sort((left, right) =>
    compareSequenceOrder(left, right, sharedTagFirstIndexes),
  );

  return new Map(
    sortedBySequence.map(({ index }, sequenceIndex) => [index, sequenceIndex]),
  );
}

/**
 * Picks the single sequence tag that governs a candidate when it carries more
 * than one. The winner is the tag whose group appears earliest in the original
 * order, breaking ties alphabetically so the choice is deterministic.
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

/**
 * Orders two candidates within the sequence pass: first by the anchor position
 * of their respective groups (ungrouped candidates anchor at their own index),
 * then — for two members of the same sequence — by air date so the saga plays
 * chronologically, and finally by original order as a stable fallback.
 */
function compareSequenceOrder<TCandidate extends PlaybackCandidate>(
  left: { candidate: TCandidate; index: number },
  right: { candidate: TCandidate; index: number },
  sharedTagFirstIndexes: Map<string, number>,
): number {
  const leftTag = sharedSequenceTag(
    left.candidate,
    left.index,
    sharedTagFirstIndexes,
  );
  const rightTag = sharedSequenceTag(
    right.candidate,
    right.index,
    sharedTagFirstIndexes,
  );
  const leftGroupIndex = leftTag
    ? (sharedTagFirstIndexes.get(leftTag) ?? left.index)
    : left.index;
  const rightGroupIndex = rightTag
    ? (sharedTagFirstIndexes.get(rightTag) ?? right.index)
    : right.index;

  if (leftGroupIndex !== rightGroupIndex) {
    return leftGroupIndex - rightGroupIndex;
  }

  if (leftTag && leftTag === rightTag) {
    const leftAirDate = parseDate(left.candidate.airDate);
    const rightAirDate = parseDate(right.candidate.airDate);

    if (
      leftAirDate !== null &&
      rightAirDate !== null &&
      leftAirDate !== rightAirDate
    ) {
      return leftAirDate - rightAirDate;
    }

    if (leftAirDate !== null && rightAirDate === null) {
      return -1;
    }

    if (leftAirDate === null && rightAirDate !== null) {
      return 1;
    }
  }

  return left.index - right.index;
}

/**
 * Ranks playback candidates best-first. The comparator applies the policy in
 * priority order, each step only breaking ties left by the previous one:
 *
 *   1. Unfinished items first, so you always resume where you left off.
 *   2. Recently played series demoted (see `recentSeriesRank`) for variety.
 *   3. Never-played items before played ones, then least-recently-played first.
 *   4. Sequence grouping (see `sequenceRankMap`) so sagas play in order.
 *   5. Original Jellyfin order as the stable final tiebreaker.
 */
export function rankPlaybackCandidates<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): TCandidate[] {
  const indexedCandidates = candidates.map((candidate, index) => ({
    candidate,
    index,
  }));
  const sequenceRanks = sequenceRankMap(indexedCandidates);
  const recentSeriesIds = context.recentSeriesIds ?? [];

  return indexedCandidates
    .sort((left, right) => {
      const leftUnfinished = isUnfinished(left.candidate);
      const rightUnfinished = isUnfinished(right.candidate);

      if (leftUnfinished !== rightUnfinished) {
        return leftUnfinished ? -1 : 1;
      }

      const leftRecentRank = recentSeriesRank(
        left.candidate.seriesId,
        recentSeriesIds,
      );
      const rightRecentRank = recentSeriesRank(
        right.candidate.seriesId,
        recentSeriesIds,
      );

      if (leftRecentRank !== rightRecentRank) {
        return leftRecentRank - rightRecentRank;
      }

      const leftLastPlayed = parseDate(left.candidate.lastPlayedDate);
      const rightLastPlayed = parseDate(right.candidate.lastPlayedDate);

      if (leftLastPlayed === null && rightLastPlayed !== null) {
        return -1;
      }

      if (leftLastPlayed !== null && rightLastPlayed === null) {
        return 1;
      }

      if (
        leftLastPlayed !== null &&
        rightLastPlayed !== null &&
        leftLastPlayed !== rightLastPlayed
      ) {
        return leftLastPlayed - rightLastPlayed;
      }

      const leftSequenceRank = sequenceRanks.get(left.index) ?? left.index;
      const rightSequenceRank = sequenceRanks.get(right.index) ?? right.index;

      if (leftSequenceRank !== rightSequenceRank) {
        return leftSequenceRank - rightSequenceRank;
      }

      return left.index - right.index;
    })
    .map(({ candidate }) => candidate);
}
