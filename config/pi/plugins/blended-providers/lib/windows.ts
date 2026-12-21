/**
 * Normalized quota windows and cycle timing.
 *
 * A quota window carries the used percentage plus enough reset timing to tell
 * whether spending is ahead of the cycle. Labels with conventional durations
 * get a default cycle; an adapter can supply an exact cycleMs when it knows one.
 */
export interface QuotaWindow {
	label: string;
	usedPercent: number;
	resetsIn?: string;
	resetsAt?: string | null;
	resetDescription?: string | null;
	slot?: string;
	/** Duration of the quota cycle in milliseconds, when known. */
	cycleMs?: number;
}

export interface QuotaSnapshot {
	provider: string;
	windows: QuotaWindow[];
	error?: string;
	fetchedAt: number;
}

const MINUTE_MS = 60_000;
const HOUR_MS = 60 * MINUTE_MS;
const DAY_MS = 24 * HOUR_MS;

/** Parse reset countdowns such as "45m", "1h49m", "6d7h", or "now". */
export function parseDurationMs(text: string | undefined): number | undefined {
	if (!text) return undefined;
	const normalized = text.trim().toLowerCase();
	if (!normalized) return undefined;
	if (normalized === "now") return 0;

	const units: Record<string, number> = {
		s: 1000,
		sec: 1000,
		second: 1000,
		seconds: 1000,
		m: MINUTE_MS,
		min: MINUTE_MS,
		minute: MINUTE_MS,
		minutes: MINUTE_MS,
		h: HOUR_MS,
		hr: HOUR_MS,
		hour: HOUR_MS,
		hours: HOUR_MS,
		d: DAY_MS,
		day: DAY_MS,
		days: DAY_MS,
		w: 7 * DAY_MS,
		week: 7 * DAY_MS,
		weeks: 7 * DAY_MS,
	};
	let total = 0;
	let matched = false;
	const pattern = /(\d+(?:\.\d+)?)\s*([a-z]+)/g;
	let consumed = 0;
	for (const match of normalized.matchAll(pattern)) {
		const start = match.index ?? 0;
		if (normalized.slice(consumed, start).trim()) return undefined;
		const amount = Number(match[1]);
		const unit = match[2] ? units[match[2]] : undefined;
		if (!Number.isFinite(amount) || unit === undefined) return undefined;
		total += amount * unit;
		matched = true;
		consumed = start + match[0].length;
	}
	if (!matched || normalized.slice(consumed).trim()) return undefined;
	return total;
}

/** Default cycle duration inferred from conventional quota labels. */
export function inferCycleMs(label: string): number | undefined {
	const normalized = label.trim().toLowerCase().replace(/\s+/g, "");
	if (!normalized) return undefined;
	if (normalized === "vibe" || normalized === "month" || normalized === "monthly") return 30 * DAY_MS;
	if (normalized === "week" || normalized === "weekly" || normalized === "wk") return 7 * DAY_MS;
	if (normalized === "day" || normalized === "daily") return DAY_MS;
	if (normalized === "hour" || normalized === "hourly") return HOUR_MS;
	const match = /^(\d+(?:\.\d+)?)(s|m|min|h|hr|d|w)$/.exec(normalized);
	if (!match) return undefined;
	const amount = Number(match[1]);
	const unit = match[2];
	if (!Number.isFinite(amount)) return undefined;
	const unitMs =
		unit === "s" ? 1000 : unit === "m" || unit === "min" ? MINUTE_MS : unit === "h" || unit === "hr" ? HOUR_MS : unit === "d" ? DAY_MS : 7 * DAY_MS;
	return amount * unitMs;
}

/**
 * Maybe attach an inferred cycle to each window before the snapshot enters the
 * cache. Explicit cycleMs from an adapter always wins.
 */
export function normalizeQuotaSnapshot(snapshot: QuotaSnapshot): QuotaSnapshot {
	return {
		...snapshot,
		windows: snapshot.windows.map((window) => {
			if (window.cycleMs !== undefined) return window;
			const cycleMs = inferCycleMs(window.label);
			return cycleMs === undefined ? window : { ...window, cycleMs };
		}),
	};
}

/** Absolute reset timestamp for a window, accounting for snapshot age. */
export function windowResetAt(window: QuotaWindow, fetchedAt: number): number | undefined {
	if (typeof window.resetsAt === "string") {
		const parsed = Date.parse(window.resetsAt);
		if (Number.isFinite(parsed)) return parsed;
	}
	const duration = parseDurationMs(window.resetsIn);
	return duration === undefined ? undefined : fetchedAt + duration;
}

/** Elapsed fraction of a window's cycle in percent, or undefined without timing. */
export function windowElapsedPercent(
	window: QuotaWindow,
	fetchedAt: number,
	now: number,
): number | undefined {
	const cycleMs = window.cycleMs ?? inferCycleMs(window.label);
	if (cycleMs === undefined || cycleMs <= 0) return undefined;
	const resetAt = windowResetAt(window, fetchedAt);
	if (resetAt === undefined) return undefined;
	const remaining = resetAt - now;
	const elapsed = Math.max(0, Math.min(cycleMs, cycleMs - remaining));
	return (elapsed / cycleMs) * 100;
}
