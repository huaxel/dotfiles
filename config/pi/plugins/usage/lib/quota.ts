/**
 * Quota snapshots for pool candidates.
 *
 * The router only understands normalized windows ({ label, usedPercent, reset
 * timing }). How a provider is queried is an adapter concern, so swapping the
 * usage source keeps the policy and routing provider-agnostic.
 */
import { fetchProviderUsage } from "./fetcher/index.js";
import { fetchVibeMistralQuota } from "./mistral-quota.ts";
import { fetchOpendesignQuota } from "./opendesign-quota.ts";
import { fetchVercelQuota } from "./vercel-quota.ts";
import { normalizeQuotaSnapshot, type QuotaSnapshot } from "./windows.ts";

export type { QuotaSnapshot, QuotaWindow } from "./windows.ts";

export const DEFAULT_QUOTA_TTL_MS = 5 * 60_000;
export const DEFAULT_QUOTA_TIMEOUT_MS = 3_000;

export interface QuotaSource {
	fetch(provider: string): Promise<QuotaSnapshot | null>;
}

function quotaErrorSnapshot(provider: string, error: string): QuotaSnapshot {
	return { provider, windows: [], error, fetchedAt: Date.now() };
}

/** Default adapter: the shared usage fetcher plus adapters for meters it lacks. */
export const usageFetcherQuotaSource: QuotaSource = {
	async fetch(provider) {
		const key = provider.trim().toLowerCase();
		try {
			if (key === "vercel-ai-gateway" || key === "vercel") {
				const snapshot = await fetchVercelQuota();
				return snapshot
					? normalizeQuotaSnapshot(snapshot)
					: quotaErrorSnapshot(provider, "Vercel Token Pass unavailable or key rejected");
			}
			if (key === "opendesign") {
				const snapshot = await fetchOpendesignQuota();
				return snapshot
					? normalizeQuotaSnapshot(snapshot)
					: quotaErrorSnapshot(provider, "OpenDesign dashboard cookie required or request failed");
			}
			if (key === "vibe") {
				const snapshot = await fetchVibeMistralQuota();
				if (snapshot) return normalizeQuotaSnapshot(snapshot);
				const fallback = await fetchProviderUsage("mistral", { timeoutMs: DEFAULT_QUOTA_TIMEOUT_MS });
				return fallback
					? normalizeQuotaSnapshot(fallback)
					: quotaErrorSnapshot(provider, "no Vibe or Mistral quota credential");
			}
			const snapshot = await fetchProviderUsage(provider, { timeoutMs: DEFAULT_QUOTA_TIMEOUT_MS });
			return snapshot
				? normalizeQuotaSnapshot(snapshot)
				: quotaErrorSnapshot(provider, "no quota adapter or credential for provider");
		} catch {
			return quotaErrorSnapshot(provider, "quota request failed");
		}
	},
};

export interface QuotaCacheOptions {
	ttlMs?: number;
	timeoutMs?: number;
	now?: () => number;
}

/**
 * Per-process cache shared by all pools. Results are cached only when they
 * contain windows; a failure is retried on the next lookup instead of pinning
 * a timeout for the full TTL. Concurrent lookups for one provider share a
 * single fetch.
 */
export class QuotaCache {
	private readonly source: QuotaSource;
	private readonly ttlMs: number;
	private readonly timeoutMs: number;
	private readonly now: () => number;
	private readonly entries = new Map<string, { snapshot: QuotaSnapshot; fetchedAt: number }>();
	private readonly inflight = new Map<string, Promise<QuotaSnapshot | undefined>>();
	private readonly errors = new Map<string, string>();

	constructor(source: QuotaSource, options: QuotaCacheOptions = {}) {
		this.source = source;
		this.ttlMs = options.ttlMs ?? DEFAULT_QUOTA_TTL_MS;
		this.timeoutMs = options.timeoutMs ?? DEFAULT_QUOTA_TIMEOUT_MS;
		this.now = options.now ?? Date.now;
	}

	async get(provider: string, options: { force?: boolean } = {}): Promise<QuotaSnapshot | undefined> {
		const key = provider.trim().toLowerCase();
		if (!key) return undefined;
		if (!options.force) {
			const cached = this.entries.get(key);
			if (cached && this.now() - cached.fetchedAt < this.ttlMs) return cached.snapshot;
		}

		const pending = this.inflight.get(key);
		if (pending) return pending;

		const request = this.fetchAndStore(key).finally(() => {
			if (this.inflight.get(key) === request) this.inflight.delete(key);
		});
		this.inflight.set(key, request);
		return request;
	}

	/** Why the last quota lookup for a meter produced no snapshot, for diagnostics. */
	lastError(provider: string): string | undefined {
		const key = provider.trim().toLowerCase();
		return key ? this.errors.get(key) : undefined;
	}

	private async fetchAndStore(key: string): Promise<QuotaSnapshot | undefined> {
		const result = await this.fetchWithTimeout(key);
		const snapshot = result.snapshot;
		if (!snapshot) {
			this.errors.set(key, result.error ?? "no quota data");
			return undefined;
		}
		if (snapshot.error) {
			this.errors.set(key, snapshot.error);
			return undefined;
		}
		if (snapshot.windows.length === 0) {
			this.errors.set(key, "no quota windows reported");
			return undefined;
		}
		this.errors.delete(key);
		const normalized = normalizeQuotaSnapshot(snapshot);
		this.entries.set(key, { snapshot: normalized, fetchedAt: this.now() });
		return normalized;
	}

	private async fetchWithTimeout(
		provider: string,
	): Promise<{ snapshot?: QuotaSnapshot; error?: string }> {
		let timer: ReturnType<typeof setTimeout> | undefined;
		try {
			return await Promise.race([
				this.source.fetch(provider).then((snapshot) => ({ snapshot: snapshot ?? undefined })),
				new Promise<{ snapshot: undefined; error: string }>((resolve) => {
					timer = setTimeout(
						() => resolve({ snapshot: undefined, error: "quota request timed out" }),
						this.timeoutMs,
					);
				}),
			]);
		} catch {
			return { error: "quota request failed" };
		} finally {
			if (timer !== undefined) clearTimeout(timer);
		}
	}
}
