import {
  buildRankingEntries,
  type DecoratedCandidate,
  type PlaybackCandidate,
  type PlaybackQueueContext,
} from "./context";
import { compareTuple } from "./keys";
import { buildSequenceUnitPlacements } from "./sequenceUnits";
import { buildStageTuple, resumeStage, UNIT_HEAD_STAGES } from "./stages";

export type RankedEntry<TCandidate extends PlaybackCandidate> = {
  entry: DecoratedCandidate<TCandidate>;
  head: DecoratedCandidate<TCandidate>;
  tuple: number[];
  withinUnitIndex: number;
};

/**
 * Assembles the final total-order sort key for every candidate:
 *
 *   [resume(self), ...UNIT_HEAD_STAGES(head), withinUnitIndex, index(self)]
 *
 * `resume` stays per-candidate so unfinished items always surface first;
 * everything after ranks the candidate where its unit head ranks, keeping
 * unit members together in within-unit order. This is the single code path
 * used by both `rankPlaybackCandidates` and `explainPlaybackRanking`.
 */
export function buildRankedEntries<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  recentSeriesIds: readonly string[],
): RankedEntry<TCandidate>[] {
  const entries = buildRankingEntries(candidates, recentSeriesIds);
  const placements = buildSequenceUnitPlacements(entries);

  return entries
    .map((entry) => {
      const placement = placements.get(entry.index);
      const head = placement?.head ?? entry;
      const withinUnitIndex = placement?.withinUnitIndex ?? 0;

      return {
        entry,
        head,
        tuple: [
          resumeStage.key(entry),
          ...buildStageTuple(UNIT_HEAD_STAGES, head),
          withinUnitIndex,
          entry.index,
        ],
        withinUnitIndex,
      };
    })
    .sort((left, right) => compareTuple(left.tuple, right.tuple));
}

export type PlaybackRankingExplanation = {
  id: string;
  isUnitHead: boolean;
  /**
   * Named sort keys in comparison order. `resume`, `withinUnitIndex`, and
   * `originalIndex` describe the candidate itself; the stage-named keys in
   * between (through `headOriginalIndex`) belong to its unit head.
   */
  keys: Record<string, number>;
  originalIndex: number;
  sequenceTag: string | null;
  tuple: number[];
};

/**
 * Debug/test view of the ranking: the same tuples the sort uses, with each
 * position labeled by its stage name, in final ranked order.
 */
export function explainPlaybackRanking<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): PlaybackRankingExplanation[] {
  return buildRankedEntries(candidates, context.recentSeriesIds ?? []).map(
    ({ entry, head, tuple, withinUnitIndex }) => ({
      id: entry.candidate.id,
      isUnitHead: head === entry,
      keys: {
        [resumeStage.name]: tuple[0],
        ...Object.fromEntries(
          UNIT_HEAD_STAGES.map((stage, index) => [
            stage.name === "originalIndex" ? "headOriginalIndex" : stage.name,
            tuple[index + 1],
          ]),
        ),
        withinUnitIndex,
        originalIndex: entry.index,
      },
      originalIndex: entry.index,
      sequenceTag: entry.sequenceTag,
      tuple,
    }),
  );
}
