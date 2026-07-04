import type {
  PlaybackCandidate,
  PlaybackQueueContext,
} from "./ranking/context";
import { buildRankedEntries } from "./ranking/explain";

export type {
  PlaybackCandidate,
  PlaybackQueueContext,
} from "./ranking/context";
export {
  explainPlaybackRanking,
  type PlaybackRankingExplanation,
} from "./ranking/explain";

export const RECENT_SERIES_HISTORY_LIMIT = 5;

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

/**
 * Ranks playback candidates best-first by computing one numeric key tuple
 * per candidate and sorting once — a total order by construction (the
 * previous branching comparator could cycle; see the F1 regression test).
 *
 * Every candidate belongs to exactly one sequence unit: the group sharing
 * its governing sequence tag, or a singleton of itself. Members are ordered
 * within their unit (play history, then continuation of the actively
 * watched series, then episode order) and the first member is the head —
 * the item that would actually play. The final tuple is:
 *
 *   [resume, ...head keys, within-unit index, original index]
 *
 * which applies the policy in priority order:
 *
 *   1. Resumable items first, so you always resume where you left off
 *      (real progress ticks and not marked played).
 *   2. Units placed where their head ranks: recently played series demoted
 *      for variety, never-played before played, least-recently-played first,
 *      then sequence grouping by tag, series start date, and episode order.
 *   3. Unit members follow their head in within-unit order.
 *   4. Original Jellyfin order as the stable final tiebreaker.
 *
 * See `ranking/stages.ts` for the named stage lists that define the policy.
 */
export function rankPlaybackCandidates<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): TCandidate[] {
  return buildRankedEntries(candidates, context.recentSeriesIds ?? []).map(
    ({ entry }) => entry.candidate,
  );
}
