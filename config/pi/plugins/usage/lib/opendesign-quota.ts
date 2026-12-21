/**
 * OpenDesign workspace quota adapter.
 *
 * The dashboard API is cookie-authenticated rather than API-key authenticated,
 * so it is opt-in through `quota-sessions.json`:
 *
 *   { "opendesign": { "cookie": "<Cookie header>", "workspaceId": "<optional>" } }
 *
 * When workspaceId is omitted, `/v1/workspaces/current` resolves it first.
 * The dashboard reports `designPlanWindows` (5h and 7d credit windows), which
 * map directly to normalized quota windows.
 */
import {
	loadQuotaSessions,
	quotaSessionCookie,
	resolveAuthValue,
} from "./fetcher/index.js";
import type { QuotaSnapshot, QuotaWindow } from "./windows.ts";

export const OPENDESIGN_API_ORIGIN = "https://amr-api.open-design.ai/api";
const FIVE_HOURS_MS = 5 * 60 * 60_000;
const SEVEN_DAYS_MS = 7 * 24 * 60 * 60_000;
const DEFAULT_TIMEOUT_MS = 3_000;

type OpenDesignFetch = (
	url: string,
	init: RequestInit,
) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>;

interface OpenDesignFetchOptions {
	cookie?: string;
	workspaceId?: string;
	fetchImpl?: OpenDesignFetch;
	timeoutMs?: number;
	now?: number;
}

export async function fetchOpendesignQuota(options: OpenDesignFetchOptions = {}): Promise<QuotaSnapshot | null> {
	const cookie = options.cookie?.trim() || quotaSessionCookie("opendesign");
	if (!cookie) return null;
	const workspaceId = options.workspaceId?.trim() || configuredWorkspaceId();

	const fetchImpl: OpenDesignFetch = options.fetchImpl ?? fetch;
	const controller = new AbortController();
	const timer = setTimeout(() => controller.abort(), options.timeoutMs ?? DEFAULT_TIMEOUT_MS);
	try {
		const resolvedWorkspace = workspaceId ?? (await resolveWorkspaceId(fetchImpl, cookie, controller.signal));
		if (!resolvedWorkspace) return null;
		const response = await fetchImpl(
			`${OPENDESIGN_API_ORIGIN}/v1/workspaces/${encodeURIComponent(resolvedWorkspace)}/dashboard`,
			{
				method: "GET",
				headers: {
					Accept: "application/json",
					Cookie: cookie,
					"x-vela-workspace-id": resolvedWorkspace,
				},
				signal: controller.signal,
			},
		);
		if (!response.ok) return null;
		const data: unknown = await response.json();
		return opendesignDashboardToSnapshot(data, options.now ?? Date.now());
	} catch {
		return null;
	} finally {
		clearTimeout(timer);
	}
}

/** Convert a workspace dashboard response to normalized windows. */
export function opendesignDashboardToSnapshot(data: unknown, fetchedAt: number = Date.now()): QuotaSnapshot | null {
	if (!isRecord(data) || !Array.isArray(data.designPlanWindows)) return null;
	const windows: QuotaWindow[] = [];
	for (const item of data.designPlanWindows) {
		if (!isRecord(item)) continue;
		if (item.kind !== "5h" && item.kind !== "7d") continue;
		const limit = numberOrUndefined(item.limitCredits);
		const remaining = numberOrUndefined(item.remainingCredits);
		if (limit === undefined || limit <= 0 || remaining === undefined) continue;
		const resetsAt = isoString(item.resetsAt);
		windows.push({
			label: item.kind === "7d" ? "Week" : "5h",
			usedPercent: percent((limit - remaining) / limit),
			cycleMs: item.kind === "7d" ? SEVEN_DAYS_MS : FIVE_HOURS_MS,
			...(resetsAt ? { resetsAt } : {}),
		});
	}
	if (windows.length === 0) return null;
	return { provider: "opendesign", windows, fetchedAt };
}

async function resolveWorkspaceId(
	fetchImpl: OpenDesignFetch,
	cookie: string,
	signal: AbortSignal,
): Promise<string | undefined> {
	const response = await fetchImpl(`${OPENDESIGN_API_ORIGIN}/v1/workspaces/current`, {
		method: "GET",
		headers: { Accept: "application/json", Cookie: cookie },
		signal,
	});
	if (!response.ok) return undefined;
	const data: unknown = await response.json();
	if (!isRecord(data)) return undefined;
	return stringOrUndefined(data.workspaceId) ?? stringOrUndefined(data.activeWorkspaceId);
}

function configuredWorkspaceId(): string | undefined {
	const envId = process.env.OPENDESIGN_WORKSPACE_ID?.trim();
	if (envId) return envId;
	const entry = loadQuotaSessions().opendesign;
	if (!isRecord(entry)) return undefined;
	return resolveAuthValue(entry.workspaceId)?.trim();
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

function stringOrUndefined(value: unknown): string | undefined {
	if (typeof value !== "string" || !value.trim()) return undefined;
	return value.trim();
}

function percent(fraction: number): number {
	return Math.max(0, Math.min(100, fraction * 100));
}

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === "object" && value !== null && !Array.isArray(value);
}
