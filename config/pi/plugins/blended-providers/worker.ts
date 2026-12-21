import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import type { Api, Model, Provider } from "@earendil-works/pi-roam/v1";
import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { SessionSettings, thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { lazyStream, loadProvider, openAICompletionsApi } from "@earendil-works/pi-roam/v1/worker";
import { createVibeRuntime } from "../vibe/lib/provider.ts";
import { VibeSessionPool } from "../vibe/lib/provider-session.ts";
import { POOL_KINDS, type PoolKind } from "./contract.ts";
import { blendedPlugin } from "./plugin.ts";
import type { CandidateConfig, PoolConfig } from "./config.ts";
import { FailureTracker } from "./lib/failures.ts";
import { candidateKey, quotaHealth, rankCandidates } from "./lib/policy.ts";
import { QuotaCache, usageFetcherQuotaSource, type QuotaSnapshot } from "./lib/quota.ts";

const ZERO_COST = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
const QUOTA_TTL_MS = 5 * 60 * 1000;
const QUOTA_TIMEOUT_MS = 3000;

/** Sticky candidate choice per pool in this session worker. */
const sticky = new Map<string, string>();
const failures = new FailureTracker();
const quotaCache = new QuotaCache(usageFetcherQuotaSource, {
	ttlMs: QUOTA_TTL_MS,
	timeoutMs: QUOTA_TIMEOUT_MS,
});

function authPath(): string | undefined {
	const dirs = [
		process.env.PI_CODING_AGENT_DIR,
		path.join(os.homedir(), "dotfiles/pi/agent"),
		path.join(os.homedir(), ".pi/agent"),
	].filter((value): value is string => typeof value === "string" && value.length > 0);
	for (const dir of dirs) {
		const candidate = path.join(dir, "auth.json");
		if (fs.existsSync(candidate)) return candidate;
	}
	return undefined;
}

function readKeys(): Record<string, string> {
	const keys: Record<string, string> = {};
	for (const provider of ["opencode-go", "vercel-ai-gateway", "opendesign", "mistral", "google"]) {
		const env = process.env[`${provider.replace(/[^a-zA-Z0-9]/g, "_").toUpperCase()}_API_KEY`];
		if (env) keys[provider] = env;
	}
	const file = authPath();
	if (file === undefined) return keys;
	try {
		const raw = JSON.parse(fs.readFileSync(file, "utf8")) as Record<string, unknown>;
		for (const [provider, entry] of Object.entries(raw)) {
			if (typeof entry !== "object" || entry === null) continue;
			const key = (entry as { key?: unknown }).key;
			if (typeof key === "string" && key.length > 0) keys[provider] = key;
		}
	} catch {
		// unreadable auth file: only env keys are used
	}
	return keys;
}

function openDesignModel(modelId: string): Model<Api> {
	return {
		id: modelId,
		name: modelId,
		api: "openai-completions",
		provider: "opendesign",
		baseUrl: "https://amr-link.open-design.ai/v1",
		reasoning: true,
		input: ["text", "image"],
		cost: { input: 0.06, output: 0.24, cacheRead: 0.0012, cacheWrite: 0 },
		contextWindow: 1050000,
		maxTokens: 393216,
	} as Model<Api>;
}

const loadedProviders = new Map<string, Promise<Provider | undefined>>();

function builtInProvider(id: string): Promise<Provider | undefined> {
	let loading = loadedProviders.get(id);
	if (loading === undefined) {
		loading = loadProvider(id as never).catch(() => undefined);
		loadedProviders.set(id, loading);
	}
	return loading;
}

interface ReadyCandidate {
	readonly index: number;
	readonly config: CandidateConfig;
	readonly model: Model<Api>;
	readonly apiKey: string;
	readonly provider: Provider;
}

async function resolveCandidate(
	candidate: CandidateConfig,
	index: number,
	vibeProvider?: Provider,
): Promise<ReadyCandidate | undefined> {
	if (candidate.provider === "vibe") {
		if (vibeProvider === undefined) return undefined;
		const model = vibeProvider.getModels().find((candidateModel) => candidateModel.id === candidate.model);
		if (model === undefined) return undefined;
		return { index, config: candidate, model, apiKey: "", provider: vibeProvider };
	}
	const keys = readKeys();
	if (candidate.provider === "opendesign") {
		const key = keys.opendesign;
		if (!key) return undefined;
		const model = openDesignModel(candidate.model);
		const streams = openAICompletionsApi();
		const provider: Provider = {
			id: "opendesign",
			name: "OpenDesign",
			auth: { apiKey: { name: "OpenDesign API key", resolve: async () => undefined } },
			chatApis: ["openai-completions"],
			getModels: () => [model],
			stream: (m, c, o) => streams.stream(m, c, o),
			streamSimple: (m, c, o) => streams.streamSimple(m, c, o),
		};
		return { index, config: candidate, model, apiKey: key, provider };
	}
	// ACP/CLI-only provider candidates (e.g. vibe) have no HTTP request code to load here.
	const provider = await builtInProvider(candidate.provider);
	if (provider === undefined) return undefined;
	const key = keys[candidate.provider];
	if (!key) return undefined;
	const model = provider.getModels().find((candidateModel) => candidateModel.id === candidate.model);
	if (model === undefined) return undefined;
	return { index, config: candidate, model, apiKey: key, provider };
}

function quotaMeter(candidate: CandidateConfig): string {
	return candidate.quotaProvider ?? candidate.provider;
}

function snapshotFor(
	candidate: CandidateConfig,
	snapshots: ReadonlyMap<string, QuotaSnapshot>,
): QuotaSnapshot | undefined {
	const snapshot = snapshots.get(quotaMeter(candidate));
	if (!snapshot || !candidate.quotaWindows) return snapshot;
	const wanted = new Set(candidate.quotaWindows.map((label) => label.trim().toLowerCase()));
	const windows = snapshot.windows.filter((window) => wanted.has(window.label.trim().toLowerCase()));
	return windows.length === snapshot.windows.length ? snapshot : { ...snapshot, windows };
}

function recentFailureKeys(ready: readonly ReadyCandidate[]): Set<string> {
	const keys = new Set<string>();
	for (const { config } of ready) {
		if (failures.isRecent(config)) keys.add(candidateKey(config));
	}
	return keys;
}

function pickBest(
	ready: readonly ReadyCandidate[],
	snapshots: ReadonlyMap<string, QuotaSnapshot>,
	pool: PoolConfig,
	exclude?: ReadonlySet<string>,
): ReadyCandidate | undefined {
	const ranked = rankCandidates(
		ready.map(({ config }) => config),
		{
			snapshot: (candidate) => snapshotFor(candidate, snapshots),
			lowReservePercent: pool.lowReservePercent,
			...(exclude ? { exclude } : {}),
		},
	);
	const first = ranked[0];
	if (!first) return undefined;
	const key = candidateKey(first.candidate);
	return ready.find(({ config }) => candidateKey(config) === key);
}

async function orderedCandidates(
	pool: PoolConfig,
	poolKey: string,
	vibeProvider?: Provider,
): Promise<ReadyCandidate[]> {
	const ready: ReadyCandidate[] = [];
	for (const [index, candidate] of pool.candidates.entries()) {
		const resolved = await resolveCandidate(candidate, index, vibeProvider);
		if (resolved !== undefined) ready.push(resolved);
	}
	if (ready.length === 0) return [];
	const meters = [...new Set(ready.map(({ config }) => quotaMeter(config)))];
	const results = await Promise.all(
		meters.map(async (meter) => [meter, await quotaCache.get(meter)] as const),
	);
	const snapshots = new Map<string, QuotaSnapshot>();
	for (const [meter, snapshot] of results) {
		if (snapshot) snapshots.set(meter, snapshot);
	}
	const recent = recentFailureKeys(ready);
	const stickyKey = sticky.get(poolKey);
	const stickyEntry = stickyKey === undefined
		? undefined
		: ready.find(({ config }) => candidateKey(config) === stickyKey);
	if (
		stickyEntry !== undefined &&
		!recent.has(candidateKey(stickyEntry.config)) &&
		quotaHealth(snapshotFor(stickyEntry.config, snapshots), pool.lowReservePercent) !== "exhausted"
	) {
		return [stickyEntry, ...ready.filter((entry) => entry !== stickyEntry)];
	}
	const selected =
		pickBest(ready, snapshots, pool, recent.size > 0 ? recent : undefined) ??
		pickBest(ready, snapshots, pool) ??
		stickyEntry;
	if (selected === undefined) return [];
	sticky.set(poolKey, candidateKey(selected.config));
	return [selected, ...ready.filter((entry) => entry !== selected)];
}

function poolProvider(entry: PoolKind, vibeProvider?: Provider): Provider {
	const { pool } = entry;
	const poolKey = `${pool.provider}/${pool.id}`;
	const virtualModel: Model<Api> = {
		id: pool.id,
		name: pool.name,
		api: "openai-completions",
		provider: entry.typeId,
		baseUrl: "http://blended.invalid/v1",
		reasoning: true,
		input: [...pool.input],
		cost: ZERO_COST,
		contextWindow: pool.contextWindow,
		maxTokens: pool.maxTokens,
	} as Model<Api>;
	const streamSimple = (
		model: Model<Api>,
		context: Parameters<Provider["streamSimple"]>[1],
		options?: Parameters<Provider["streamSimple"]>[2],
	) => {
		let chosen: ReadyCandidate | undefined;
		return lazyStream(
			model,
			async () => {
				const ordered = await orderedCandidates(pool, poolKey, vibeProvider);
				chosen = ordered[0];
				if (chosen === undefined) throw new Error(`local.blended: no available HTTP candidate for ${poolKey}`);
				return chosen.provider.streamSimple(chosen.model, context as any, {
					...(options as any),
					...(chosen.apiKey ? { apiKey: chosen.apiKey } : {}),
				});
			},
			{
				onResult: (message) => {
					if (chosen === undefined) return;
					const candidate = { provider: chosen.config.provider, model: chosen.config.model };
					if (message?.stopReason === "error") {
						failures.record(candidate, (message as { errorMessage?: string }).errorMessage);
					} else if (message?.stopReason !== "aborted") {
						failures.clear(candidate);
					}
				},
			},
			options?.signal,
		);
	};
	return {
		id: entry.typeId,
		name: pool.provider === "blended" ? "Blended" : pool.provider,
		auth: { apiKey: { name: `${pool.name} (blended pool)`, resolve: async () => undefined } },
		chatApis: ["openai-completions"],
		getModels: () => [virtualModel],
		stream: (model, context, options) => streamSimple(model, context as never, options as never),
		streamSimple,
	};
}

export default defineFacet((host, self) => {
	for (const entry of POOL_KINDS) {
		thingHarness(self, entry.Kind);
	}
	contribute(host, blendedPlugin.id("provider"), (part) => {
		const settings = part.registry(SessionSettings);
		const getCwd = () => {
			const s = settings.value;
			if (s && s.known) {
				const own = s.conversations.get(s.main)?.location;
				const location = own === undefined ? s.location : own;
				if (location?.folder) return location.folder;
			}
			return process.cwd();
		};
		const pool = new VibeSessionPool({});
		const runtime = createVibeRuntime({
			pool,
			getCwd,
			getSessionId: () => undefined,
			getSettings: () => ({}),
		});
		part.contribute(
			ModelProviderCode,
			POOL_KINDS.map((entry) => ({
				kind: entry.Kind.name,
				load: async () => poolProvider(entry, runtime.provider),
			})),
		);
	});
});
