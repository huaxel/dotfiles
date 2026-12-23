import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import type { Api, Model, Provider } from "@earendil-works/pi-roam/v1";
import { bool, contribute, defineFacet, obj, opt } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins, thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { lazyStream, loadProvider, openAICompletionsApi } from "@earendil-works/pi-roam/v1/worker";
import { POOL_KINDS, type PoolKind } from "./contract.ts";
import { blendedPlugin } from "./plugin.ts";
import type { CandidateConfig, PoolConfig } from "./config.ts";
import { FailureTracker } from "./lib/failures.ts";
import { candidateKey, quotaHealth, quotaPace, quotaRemainingPercent, rankCandidates } from "./lib/policy.ts";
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

function currentVibeProvider(): Provider | undefined {
	return (globalThis as Record<symbol, unknown>)[Symbol.for("local.vibe.provider")] as Provider | undefined;
}

async function resolveCandidate(
	candidate: CandidateConfig,
	index: number,
): Promise<ReadyCandidate | undefined> {
	if (candidate.provider === "vibe") {
		const provider = currentVibeProvider();
		if (provider === undefined) return undefined;
		const model = provider.getModels().find((candidateModel) => candidateModel.id === candidate.model);
		if (model === undefined) return undefined;
		return { index, config: candidate, model, apiKey: "", provider };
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
): Promise<ReadyCandidate[]> {
	const ready: ReadyCandidate[] = [];
	for (const [index, candidate] of pool.candidates.entries()) {
		const resolved = await resolveCandidate(candidate, index);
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


function formatNumber(value: number): string {
	if (!Number.isFinite(value)) return "?";
	return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

function formatPressure(pressure: number): string {
	return Number.isFinite(pressure) ? pressure.toFixed(2) : "infinite";
}

function formatQuotaWindow(window: QuotaSnapshot["windows"][number]): string {
	const reset = window.resetsIn
		? `resets in ${window.resetsIn}`
		: window.resetsAt
			? `resets ${String(window.resetsAt)}`
			: undefined;
	return `${window.label} ${formatNumber(window.usedPercent)}%${reset ? ` (${reset})` : ""}`;
}

async function formatBlendedStatus(refresh: boolean): Promise<string> {
	const now = Date.now();
	const lines: string[] = [];
	for (const entry of POOL_KINDS) {
		const { pool } = entry;
		const poolKey = `${pool.provider}/${pool.id}`;
		const currentKey = sticky.get(poolKey);
		lines.push(`${pool.provider}/${pool.id} (${pool.name})`);
		lines.push(`  session route: ${currentKey ? currentKey.replace("\u0000", "/") : "none (new sessions pick by quota pace)"}`);
		const meters = [...new Set(pool.candidates.map((candidate) => quotaMeter(candidate)))];
		const results = await Promise.all(
			meters.map(async (meter) => [meter, await quotaCache.get(meter, { force: refresh })] as const),
		);
		const snapshots = new Map<string, QuotaSnapshot>();
		for (const [meter, snapshot] of results) {
			if (snapshot) snapshots.set(meter, snapshot);
		}
		for (const [index, candidate] of pool.candidates.entries()) {
			const available = (await resolveCandidate(candidate, index)) !== undefined;
			const snapshot = snapshotFor(candidate, snapshots);
			const health = quotaHealth(snapshot, pool.lowReservePercent);
			const remaining = quotaRemainingPercent(snapshot);
			const pace = quotaPace(snapshot, now);
			const parts = [available ? "available" : "unavailable", health];
			if (failures.isRecent(candidate)) parts.push("recent failure");
			if (remaining !== undefined) parts.push(`remaining ${formatNumber(remaining)}%`);
			if (pace) parts.push(`${pace.state} pace ${formatPressure(pace.pressure)}`);
			else if (snapshot && health !== "unknown") parts.push("pace unknown");
			if (snapshot && snapshot.windows.length > 0) parts.push(snapshot.windows.map(formatQuotaWindow).join(", "));
			const current = candidateKey(candidate) === currentKey;
			lines.push(`  ${current ? "[x]" : "[ ]"} ${candidate.provider}/${candidate.model}: ${parts.join(", ")}`);
		}
	}
	return lines.join("\n");
}

function poolProvider(entry: PoolKind): Provider {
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
				const ordered = await orderedCandidates(pool, poolKey);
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
	self.contribute(
		ModelProviderCode,
		POOL_KINDS.map((entry) => ({
			kind: entry.Kind.name,
			load: async () => poolProvider(entry),
		})),
	);
	contribute(host, blendedPlugin.id("status"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: blendedPlugin.id("status-tool"),
				tools: [
					defineTool({
						name: "blended_status",
						direct: true,
						description:
							"Report blended pool routes, candidate availability, recent failures, quota windows, and cycle pace. Set refresh=true to bypass cached quota snapshots.",
						parameters: obj({ refresh: opt(bool()) }),
						execute: async (params) => ({
							output: [{ type: "text" as const, text: await formatBlendedStatus(params.refresh === true) }],
						}),
					}),
				],
			}),
		]);
	});
});
