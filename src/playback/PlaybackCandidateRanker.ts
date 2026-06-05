export type PlaybackCandidate = {
  airDate?: string | null;
  id: string;
  lastPlayedDate?: string | null;
  playbackPositionTicks?: number | null;
  seriesId?: string | null;
  sequenceTags?: string[] | null;
};

export type PlaybackQueueContext = {
  excludedSeriesId?: string | null;
};

function isUnfinished(candidate: PlaybackCandidate): boolean {
  return (candidate.playbackPositionTicks ?? 0) > 0;
}

function isExcludedSeries(
  candidate: PlaybackCandidate,
  context: PlaybackQueueContext,
): boolean {
  return Boolean(
    context.excludedSeriesId && candidate.seriesId === context.excludedSeriesId,
  );
}

function parseDate(value?: string | null): number | null {
  if (!value) {
    return null;
  }

  const timestamp = Date.parse(value);

  return Number.isNaN(timestamp) ? null : timestamp;
}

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

export function rankPlaybackCandidates<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): TCandidate[] {
  const indexedCandidates = candidates.map((candidate, index) => ({
    candidate,
    index,
  }));
  const sequenceRanks = sequenceRankMap(indexedCandidates);

  return indexedCandidates
    .sort((left, right) => {
      const leftUnfinished = isUnfinished(left.candidate);
      const rightUnfinished = isUnfinished(right.candidate);

      if (leftUnfinished !== rightUnfinished) {
        return leftUnfinished ? -1 : 1;
      }

      const leftExcludedSeries = isExcludedSeries(left.candidate, context);
      const rightExcludedSeries = isExcludedSeries(right.candidate, context);

      if (leftExcludedSeries !== rightExcludedSeries) {
        return leftExcludedSeries ? 1 : -1;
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
