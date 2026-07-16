import {
  buildRankingEntries,
  partitionPlaybackCandidates,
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
 * Assembles the final total-order sort key for every eligible candidate:
 *
 *   [resume(self), ...UNIT_HEAD_STAGES(head), withinUnitIndex, index(self)]
 *
 * Hard-excluded candidates (`excludeItemIds`/`excludeSeriesIds` in the
 * context) are dropped before any key is computed, so they cannot influence
 * sequence grouping or tiebreaks and are never returned. `resume` stays
 * per-candidate so unfinished items always surface first; everything after
 * ranks the candidate where its unit head ranks, keeping unit members
 * together in within-unit order. This is the single code path used by both
 * `rankPlaybackCandidates` and `explainPlaybackRanking`.
 */
export function buildRankedEntries<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): RankedEntry<TCandidate>[] {
  const { eligible } = partitionPlaybackCandidates(candidates, context);
  const entries = buildRankingEntries(eligible, context);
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
  /** True when the candidate was hard-excluded and never ranked. */
  excluded: boolean;
  id: string;
  isUnitHead: boolean;
  /**
   * Named sort keys in comparison order. `resume`, `withinUnitIndex`, and
   * `originalIndex` describe the candidate itself; the stage-named keys in
   * between (through `headOriginalIndex`) belong to its unit head.
   * Empty for excluded candidates, which are never assigned keys.
   */
  keys: Record<string, number>;
  originalIndex: number;
  sequenceTag: string | null;
  tuple: number[];
};

/**
 * Debug/test view of the ranking: the same tuples the sort uses, with each
 * position labeled by its stage name, in final ranked order. Hard-excluded
 * candidates are appended after the ranked entries with `excluded: true`
 * and no keys, so one dump answers both "why did X win" and "why is Y
 * missing".
 */
export function explainPlaybackRanking<TCandidate extends PlaybackCandidate>(
  candidates: TCandidate[],
  context: PlaybackQueueContext = {},
): PlaybackRankingExplanation[] {
  const { excluded } = partitionPlaybackCandidates(candidates, context);

  return [
    ...buildRankedEntries(candidates, context).map(
      ({ entry, head, tuple, withinUnitIndex }) => ({
        excluded: false,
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
    ),
    ...excluded.map((candidate) => ({
      excluded: true,
      id: candidate.id,
      isUnitHead: false,
      keys: {},
      originalIndex: candidates.indexOf(candidate),
      sequenceTag: null,
      tuple: [],
    })),
  ];
}
