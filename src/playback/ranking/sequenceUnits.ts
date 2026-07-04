import type { DecoratedCandidate, PlaybackCandidate } from "./context";
import { compareTuple } from "./keys";
import { buildStageTuple, WITHIN_UNIT_STAGES } from "./stages";

/**
 * Every candidate belongs to exactly one sequence unit: the group of all
 * candidates sharing its governing sequence tag, or a singleton unit of
 * itself when it has none. A unit competes against outsiders through its
 * head — the member that would actually play first — and its members keep
 * their within-unit order behind it.
 */
export type SequenceUnitPlacement<TCandidate extends PlaybackCandidate> = {
  head: DecoratedCandidate<TCandidate>;
  withinUnitIndex: number;
};

export function buildSequenceUnitPlacements<
  TCandidate extends PlaybackCandidate,
>(
  entries: DecoratedCandidate<TCandidate>[],
): Map<number, SequenceUnitPlacement<TCandidate>> {
  const units = new Map<string, DecoratedCandidate<TCandidate>[]>();
  const placements = new Map<number, SequenceUnitPlacement<TCandidate>>();

  for (const entry of entries) {
    if (!entry.sequenceTag) {
      placements.set(entry.index, { head: entry, withinUnitIndex: 0 });
      continue;
    }

    const members = units.get(entry.sequenceTag) ?? [];

    members.push(entry);
    units.set(entry.sequenceTag, members);
  }

  for (const members of units.values()) {
    const ordered = [...members].sort((left, right) =>
      compareTuple(
        buildStageTuple(WITHIN_UNIT_STAGES, left),
        buildStageTuple(WITHIN_UNIT_STAGES, right),
      ),
    );
    const head = ordered[0];

    ordered.forEach((entry, withinUnitIndex) => {
      placements.set(entry.index, { head, withinUnitIndex });
    });
  }

  return placements;
}
