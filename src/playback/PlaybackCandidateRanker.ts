export type PlaybackCandidate = {
  id: string;
  lastPlayedDate?: string | null;
  playCount?: number | null;
  playbackPositionTicks?: number | null;
  seriesId?: string | null;
};

function isSameShow(
  active: PlaybackCandidate,
  candidate: PlaybackCandidate,
): boolean {
  return Boolean(active.seriesId && candidate.seriesId === active.seriesId);
}

function hasBeenPlayed(candidate: PlaybackCandidate): boolean {
  return (candidate.playCount ?? 0) > 0;
}

function isUnfinished(candidate: PlaybackCandidate): boolean {
  return (candidate.playbackPositionTicks ?? 0) > 0;
}

function lastPlayedRank(candidate: PlaybackCandidate): number {
  if (!candidate.lastPlayedDate) {
    return Number.NEGATIVE_INFINITY;
  }

  const timestamp = Date.parse(candidate.lastPlayedDate);

  return Number.isNaN(timestamp) ? Number.NEGATIVE_INFINITY : timestamp;
}

export function rankPlaybackCandidates<TCandidate extends PlaybackCandidate>(
  active: PlaybackCandidate,
  candidates: TCandidate[],
): TCandidate | null {
  return (
    candidates
      .map((candidate, index) => ({ candidate, index }))
      .sort((left, right) => {
        const leftUnfinished = isUnfinished(left.candidate);
        const rightUnfinished = isUnfinished(right.candidate);

        if (leftUnfinished !== rightUnfinished) {
          return leftUnfinished ? -1 : 1;
        }

        const leftSameShow = isSameShow(active, left.candidate);
        const rightSameShow = isSameShow(active, right.candidate);

        if (leftSameShow !== rightSameShow) {
          return leftSameShow ? 1 : -1;
        }

        const leftPlayed = hasBeenPlayed(left.candidate);
        const rightPlayed = hasBeenPlayed(right.candidate);

        if (leftPlayed !== rightPlayed) {
          return leftPlayed ? 1 : -1;
        }

        const leftLastPlayed = lastPlayedRank(left.candidate);
        const rightLastPlayed = lastPlayedRank(right.candidate);

        if (leftLastPlayed !== rightLastPlayed) {
          return leftLastPlayed - rightLastPlayed;
        }

        return left.index - right.index;
      })[0]?.candidate ?? null
  );
}
