/**
 * Pure routing policy: quota health, pace-aware ranking, and retry classification.
 *
 * Nothing here knows a provider id or model id. A candidate is a named
 * provider/model pair; its snapshot is a generic list of usage windows.
 */
import type { QuotaSnapshot } from "./quota.ts";
import { windowElapsedPercent } from "./windows.ts";

export type CandidateHealth = "healthy" | "unknown" | "low" | "exhausted";
export type PaceState = "under" | "unknown" | "over";

export interface PolicyCandidate {
	provider: string;
	model: string;
}

export interface QuotaPace {
	/** Worst usage-to-elapsed ratio across timed windows; below 1 is under pace. */
	pressure: number;
	state: "under" | "over";
}

export interface RankedCandidate<TCandidate extends PolicyCandidate> {
	candidate: TCandidate;
	health: CandidateHealth;
	/** Tightest remaining percentage across all windows; undefined when quota is unknown. */
	remainingPercent?: number;
	/** Usage relative to the quota cycle, when any window has enough timing metadata. */
	pace?: QuotaPace;
	paceState: PaceState;
}

/** Stable identity for one physical model in this pool. */
export function candidateKey(candidate: PolicyCandidate): string {
	return `${candidate.provider}\u0000${candidate.model}`;
}

/**
 * A candidate is only as healthy as its tightest window: a weekly or 5-hour
 * cap can exhaust a provider just like a monthly one.
 */
export function quotaHealth(snapshot: QuotaSnapshot | undefined, lowReservePercent: number): CandidateHealth {
	if (!snapshot || snapshot.windows.length === 0) return "unknown";
	if (snapshot.windows.some((window) => window.usedPercent >= 100)) return "exhausted";
	if (snapshot.windows.some((window) => remainingPercentOf(window.usedPercent) <= lowReservePercent)) {
		return "low";
	}
	return "healthy";
}

export function quotaRemainingPercent(snapshot: QuotaSnapshot | undefined): number | undefined {
	if (!snapshot || snapshot.windows.length === 0) return undefined;
	return Math.min(...snapshot.windows.map((window) => remainingPercentOf(window.usedPercent)));
}

function remainingPercentOf(usedPercent: number): number {
	if (!Number.isFinite(usedPercent)) return 0;
	return Math.max(0, Math.min(100, 100 - usedPercent));
}

/**
 * Compare each timed window's usage percentage with the elapsed fraction of
 * its cycle. The worst (highest) pressure across windows decides the
 * candidate's state: below 1 means spending slower than the cycle is burning.
 * A window without cycle/reset timing cannot contribute; if no window has it,
 * the candidate's pace is unknown and ranking falls back to remaining quota.
 */
export function quotaPace(snapshot: QuotaSnapshot | undefined, now: number): QuotaPace | undefined {
	if (!snapshot || snapshot.windows.length === 0) return undefined;
	let pressure: number | undefined;
	for (const window of snapshot.windows) {
		const elapsedPercent = windowElapsedPercent(window, snapshot.fetchedAt, now);
		if (elapsedPercent === undefined) continue;
		const usedPercent = Number.isFinite(window.usedPercent) ? Math.max(0, window.usedPercent) : 0;
		const windowPressure =
			elapsedPercent <= 0 ? (usedPercent > 0 ? Number.POSITIVE_INFINITY : 0) : usedPercent / elapsedPercent;
		if (pressure === undefined || windowPressure > pressure) pressure = windowPressure;
	}
	if (pressure === undefined) return undefined;
	return { pressure, state: pressure <= 1 ? "under" : "over" };
}

const HEALTH_ORDER: Readonly<Record<CandidateHealth, number>> = {
	healthy: 0,
	unknown: 1,
	low: 2,
	exhausted: 3,
};

const PACE_ORDER: Readonly<Record<PaceState, number>> = {
	under: 0,
	unknown: 1,
	over: 2,
};

export interface RankOptions<TCandidate extends PolicyCandidate> {
	snapshot: (candidate: TCandidate) => QuotaSnapshot | undefined;
	lowReservePercent: number;
	/** Evaluation time for cycle pacing; defaults to the current time. */
	now?: number;
	/** Candidates to leave out (for example the one that just failed with a quota error). */
	exclude?: ReadonlySet<string>;
}

/**
 * Order selectable candidates for a new assignment. Known healthy quota beats
 * unknown quota, unknown beats known-low, and exhausted candidates come last
 * only as a fallback when every pool member is exhausted.
 *
 * Within the healthy tier, an under-pace candidate wins over one with unknown
 * pace, which wins over one spending ahead of its cycle. Under-pace candidates
 * are ordered by the lowest pressure, then by most remaining quota; unknown
 * pace and other health tiers fall back to remaining quota. Ties keep config
 * order.
 */
export function rankCandidates<TCandidate extends PolicyCandidate>(
	candidates: readonly TCandidate[],
	options: RankOptions<TCandidate>,
): RankedCandidate<TCandidate>[] {
	const now = options.now ?? Date.now();
	const ranked = candidates
		.filter((candidate) => !options.exclude?.has(candidateKey(candidate)))
		.map((candidate, index) => {
			const snapshot = options.snapshot(candidate);
			const pace = quotaPace(snapshot, now);
			const paceState: PaceState = pace?.state ?? "unknown";
			return {
				candidate,
				health: quotaHealth(snapshot, options.lowReservePercent),
				remainingPercent: quotaRemainingPercent(snapshot),
				...(pace ? { pace } : {}),
				paceState,
				index,
			};
		});
	ranked.sort((left, right) => {
		const healthDelta = HEALTH_ORDER[left.health] - HEALTH_ORDER[right.health];
		if (healthDelta !== 0) return healthDelta;
		if (left.health === "healthy") {
			const paceDelta = PACE_ORDER[left.paceState] - PACE_ORDER[right.paceState];
			if (paceDelta !== 0) return paceDelta;
			if (left.pace && right.pace && left.pace.pressure !== right.pace.pressure) {
				if (Number.isFinite(left.pace.pressure) && Number.isFinite(right.pace.pressure)) {
					return left.pace.pressure - right.pace.pressure;
				}
				return left.pace.pressure < right.pace.pressure ? -1 : 1;
			}
		}
		const leftRemaining = left.remainingPercent ?? -1;
		const rightRemaining = right.remainingPercent ?? -1;
		if (leftRemaining !== rightRemaining) return rightRemaining - leftRemaining;
		return left.index - right.index;
	});
	return ranked.map(({ candidate, health, remainingPercent, pace, paceState }) => ({
		candidate,
		health,
		...(remainingPercent !== undefined ? { remainingPercent } : {}),
		...(pace ? { pace } : {}),
		paceState,
	}));
}

const SWITCH_WORTHY_ERROR =
	/rate[\s_-]?limit|quota|usage[\s_-]?limit|insufficient|billing|credit|exhaust|too many requests|overloaded|service unavailable|\b(?:402|429|503|529)\b/i;

/**
 * Whether a failed request is likely to succeed on a different provider.
 * Context-overflow and ordinary API errors stay on the same model so the
 * provider prompt cache and compaction path are not disturbed.
 */
export function failureWarrantsSwitch(errorMessage: string | undefined): boolean {
	return typeof errorMessage === "string" && SWITCH_WORTHY_ERROR.test(errorMessage);
}
