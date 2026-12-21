/**
 * Vercel AI Gateway credit quota adapter.
 *
 * GET /v1/credits reports the Token Pass monthly grant and, on plans with one,
 * its fixed 5-hour window. Paid balances alone carry no cycle, so they produce
 * no quota windows and the candidate stays quota-unknown.
 */
import { authCredential } from "./fetcher/index.js";
import type { QuotaSnapshot, QuotaWindow } from "./windows.ts";

export const VERCEL_CREDITS_URL = "https://ai-gateway.vercel.sh/v1/credits";

const DAY_MS = 24 * 60 * 60_000;
const FIVE_HOURS_MS = 5 * 60 * 60_000;
const DEFAULT_TIMEOUT_MS = 3_000;

type VercelFetch = (
	url: string,
	init: RequestInit,
) => Promise<{ ok: boolean; json(): Promise<unknown> }>;

interface VercelFetchOptions {
	apiKey?: string;
	fetchImpl?: VercelFetch;
	timeoutMs?: number;
	now?: number;
}

/** Fetch and normalize the gateway's credit balance and Token Pass windows. */
export async function fetchVercelQuota(options: VercelFetchOptions = {}): Promise<QuotaSnapshot | null> {
	const apiKey =
		options.apiKey?.trim() ||
		process.env.AI_GATEWAY_API_KEY?.trim() ||
		authCredential("vercel-ai-gateway");
	if (!apiKey) return null;

	const fetchImpl: VercelFetch = options.fetchImpl ?? fetch;
	const controller = new AbortController();
	const timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
	const timer = setTimeout(() => controller.abort(), timeoutMs);
	try {
		const response = await fetchImpl(VERCEL_CREDITS_URL, {
			method: "GET",
			headers: {
				Authorization: `Bearer ${apiKey}`,
				"Content-Type": "application/json",
			},
			signal: controller.signal,
		});
		if (!response.ok) return null;
		const data: unknown = await response.json();
		return vercelCreditsToSnapshot(data, options.now ?? Date.now());
	} catch {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

/** Convert the wire response to normalized windows; malformed fields are ignored. */
export function vercelCreditsToSnapshot(data: unknown, fetchedAt: number = Date.now()): QuotaSnapshot | null {
	if (!isRecord(data)) return null;
	const tokenPass = data.token_pass;
	if (!isRecord(tokenPass)) return null;

	const windows: QuotaWindow[] = [];
	const granted = numberOrUndefined(tokenPass.granted);
	const remaining = numberOrUndefined(tokenPass.remaining);
	if (granted !== undefined && granted > 0 && remaining !== undefined) {
		const resetsAt = isoString(tokenPass.resets_at);
		windows.push({
			label: "Token Pass",
			usedPercent: percent((granted - remaining) / granted),
			cycleMs: 30 * DAY_MS,
			...(resetsAt ? { resetsAt } : {}),
		});
	}

	const window = tokenPass.window;
	if (isRecord(window)) {
		const limit = numberOrUndefined(window.limit);
		const used = numberOrUndefined(window.used);
		if (limit !== undefined && limit > 0 && used !== undefined) {
			const resetsAt = isoString(window.resets_at);
			windows.push({
				label: "5h",
				usedPercent: percent(used / limit),
				cycleMs: FIVE_HOURS_MS,
				...(resetsAt ? { resetsAt } : {}),
			});
		}
	}

	if (windows.length === 0) return null;
	return { provider: "vercel-ai-gateway", windows, fetchedAt };
}

function numberOrUndefined(value: unknown): number | undefined {
	if (typeof value === "number") return Number.isFinite(value) ? value : undefined;
	if (typeof value !== "string" || !value.trim()) return undefined;
	const parsed = Number(value);
	return Number.isFinite(parsed) ? parsed : undefined;
}

function isoString(value: unknown): string | undefined {
	if (typeof value !== "string" || !value.trim()) return undefined;
	return Number.isFinite(Date.parse(value)) ? value : undefined;
}

function percent(fraction: number): number {
	return Math.max(0, Math.min(100, fraction * 100));
}

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === "object" && value !== null && !Array.isArray(value);
}
