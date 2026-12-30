import type { QuotaWindowKind } from "./quota-types.ts";
/**
 * The cadence implied by a window's nominal length.
 *
 * Deliberately coarse: it exists so consumers can group, order, and pace
 * windows without re-parsing display labels, not to name the provider's plan
 * semantics. Returns `undefined` when the length is unknown, which is an
 * honest answer rather than a guess.
 */
export declare function kindForWindowMinutes(minutes: number | undefined): QuotaWindowKind | undefined;
/**
 * Display label for a window of a known length, used when the provider reports
 * the duration but not a name. Providers move windows between plan tiers, so a
 * label derived from the duration stays true where a positional one would not.
 */
export declare function labelForWindowMinutes(minutes: number | undefined, fallback?: string): string;
