/**
 * Approximate context-window gauge, adapted from pi-context-bundle's optional request gauge.
 */
export const GAUGE_SILENT_BELOW = 50;
export const GAUGE_PRESSURE_AT = 75;

function estimateChars(value: unknown): number {
	if (typeof value === "string") return value.length;
	if (Array.isArray(value)) return value.reduce((sum, item) => sum + estimateChars(item), 0);
	if (value && typeof value === "object") {
		let sum = 0;
		for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
			if (key === "role" || key === "timestamp") continue;
			sum += key.length + estimateChars(item);
		}
		return sum;
	}
	if (value === null || value === undefined) return 0;
	return String(value).length;
}

export function estimateContextTokens(messages: readonly unknown[]): number {
	let total = 0;
	for (const message of messages) {
		if (!message || typeof message !== "object") continue;
		const entry = message as { role?: unknown };
		if (entry.role === "system") continue;
		total += estimateChars(message);
	}
	return Math.ceil(total / 4);
}

export function formatGauge(tokens: number, contextWindow: number): string | undefined {
	if (!Number.isFinite(tokens) || !Number.isFinite(contextWindow) || contextWindow <= 0) return undefined;
	const percent = Math.max(0, Math.min(100, (tokens / contextWindow) * 100));
	if (percent < GAUGE_SILENT_BELOW) return undefined;
	const rounded = Math.round(percent);
	const source = "approximate retained context; system prompt and tool definitions excluded";
	if (percent >= GAUGE_PRESSURE_AT) {
		return `<context-gauge> ${rounded}% of the window in use (${source}). `
			+ "Near the limit: restore evidence with projection_unfold or fold finished results instead of re-reading, keep verification steps, and expect a compaction or restart if usage keeps rising.</context-gauge>";
	}
	return `<context-gauge> ${rounded}% of the window in use (${source}). `
		+ "Room remains: work at full depth rather than shortening your reasoning, verification, or output to save context.</context-gauge>";
}
