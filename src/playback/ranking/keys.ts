/**
 * Sentinels and normalization helpers for playback rank keys.
 *
 * Every rank key is a number and every comparison is ascending, so the
 * sentinels encode the missing-value policy explicitly:
 * items we have never played should surface first, while items missing
 * ordering metadata (air date, season, episode) should sort last.
 */

/** Never-played candidates sort before any played candidate. */
export const NEVER_PLAYED = Number.NEGATIVE_INFINITY;

/** Missing air date / season / episode metadata sorts last. */
export const MISSING_LAST = Number.MAX_SAFE_INTEGER;

/** Series absent from the recent history sort first (soft demotion). */
export const NOT_RECENT = -1;

/** Candidates that do not continue a recently played series sort last. */
export const NO_CONTINUATION = Number.MAX_SAFE_INTEGER;

export function parseDate(value?: string | null): number | null {
  if (!value) {
    return null;
  }

  const timestamp = Date.parse(value);

  return Number.isNaN(timestamp) ? null : timestamp;
}

export function rankDate(
  value?: string | null,
  fallback: number = MISSING_LAST,
): number {
  return parseDate(value) ?? fallback;
}

export function rankNumber(value?: number | null): number {
  return value ?? MISSING_LAST;
}

export function compareNumbers(left: number, right: number): number {
  return left === right ? 0 : left - right;
}

export function compareTuple(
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
