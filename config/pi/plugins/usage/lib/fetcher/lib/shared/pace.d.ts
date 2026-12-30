import type { QuotaWindow } from "./quota-types.ts";
/**
 * Pace of a quota window: how much of the budget even use would have spent by
 * now (the even-use mark), and whether the observed spend runs out before the
 * window resets. Pure; the caller supplies the clock.
 *
 * Idea ported from `@jack-yang/pi-quota` `core/pace.ts` (itself a port of
 * opencode-quota), re-expressed against this package's `usedPercent` windows.
 */
/** Within this many percentage points of even use counts as on track. */
export declare const PACE_ON_TRACK_POINTS = 5;
export type PaceKind = "spare" | "on_track" | "fast";
export interface Pace {
    /** Percent of the window's budget that even use would have spent by now. */
    evenUsedPercent: number;
    kind: PaceKind;
    /** Only for `fast`: too little of the window has passed for a run-out estimate. */
    early?: true;
    /** Only for `fast`: when the budget runs out at the pace so far, always before the reset. */
    runsOutInMs?: number;
}
/**
 * The pace of one window, or `undefined` when it cannot be known: no reset
 * time, no nominal window length, or the clock sits outside the window.
 *
 * `fast` never means "wrong", only "spending faster than the window refills";
 * a consumer decides whether to surface it.
 */
export declare function paceOf(window: QuotaWindow, nowMs?: number): Pace | undefined;
