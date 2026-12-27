import fs from "node:fs";
import os from "node:os";
import path from "node:path";

export interface CandidateConfig {
	readonly provider: string;
	readonly model: string;
	readonly quotaProvider?: string;
	readonly quotaWindows?: readonly string[];
}

export interface PoolConfig {
	readonly provider: string;
	readonly id: string;
	readonly name: string;
	readonly candidates: readonly CandidateConfig[];
	readonly thinkingLevels?: readonly string[];
	readonly contextWindow: number;
	readonly maxTokens: number;
	readonly input: readonly ("text" | "image")[];
	readonly lowReservePercent: number;
}

function agentDir(): string {
	return process.env.PI_CODING_AGENT_DIR?.trim() || path.join(os.homedir(), "dotfiles/pi/agent");
}

export function blendedConfigPath(): string {
	const override = process.env.PI_BLENDED_PROVIDERS_CONFIG?.trim();
	if (!override) return path.join(agentDir(), "blended-providers.json");
	return override.startsWith("~") ? path.join(os.homedir(), override.slice(1)) : override;
}

export function loadPools(): PoolConfig[] {
	let raw: unknown;
	try {
		raw = JSON.parse(fs.readFileSync(blendedConfigPath(), "utf8"));
	} catch {
		return [];
	}
	const entries = (raw as { pools?: unknown } | null)?.pools;
	if (!Array.isArray(entries)) return [];
	const pools: PoolConfig[] = [];
	const seen = new Set<string>();
	for (const entry of entries) {
		if (typeof entry !== "object" || entry === null) continue;
		const item = entry as Record<string, unknown>;
		if (typeof item.provider !== "string" || typeof item.id !== "string") continue;
		const provider = item.provider.trim();
		const id = item.id.trim();
		if (!provider || !id || !/^[a-zA-Z0-9._-]+$/.test(provider) || !/^[a-zA-Z0-9._:-]+$/.test(id)) continue;
		const key = `${provider}/${id}`;
		if (seen.has(key)) continue;
		const rawCandidates = item.candidates;
		if (!Array.isArray(rawCandidates) || rawCandidates.length === 0) continue;
		const candidates: CandidateConfig[] = [];
		for (const candidate of rawCandidates) {
			if (typeof candidate !== "object" || candidate === null) continue;
			const c = candidate as Record<string, unknown>;
			if (typeof c.provider !== "string" || typeof c.model !== "string") continue;
			const quotaWindows = Array.isArray(c.quotaWindows)
				? c.quotaWindows.filter((w): w is string => typeof w === "string")
				: undefined;
			candidates.push({
				provider: c.provider,
				model: c.model,
				quotaProvider: typeof c.quotaProvider === "string" ? c.quotaProvider : undefined,
				quotaWindows,
			});
		}
		if (candidates.length === 0) continue;
		seen.add(key);
		const thinkingLevels = Array.isArray(item.thinkingLevels)
			? item.thinkingLevels.filter((l): l is string => typeof l === "string")
			: undefined;
		const input: ("text" | "image")[] = Array.isArray(item.input)
			? item.input.filter((i): i is "text" | "image" => i === "text" || i === "image")
			: ["text", "image"];
		pools.push({
			provider,
			id,
			name: typeof item.name === "string" && item.name.trim() ? item.name.trim() : id,
			candidates,
			thinkingLevels,
			contextWindow: typeof item.contextWindow === "number" && item.contextWindow > 0 ? item.contextWindow : 1048576,
			maxTokens: typeof item.maxTokens === "number" && item.maxTokens > 0 ? item.maxTokens : 128000,
			input: input.length > 0 ? input : ["text"],
			lowReservePercent:
				typeof item.lowReservePercent === "number" && item.lowReservePercent >= 0
					? item.lowReservePercent
					: 10,
		});
	}
	return pools;
}

export function poolKindShort(pool: PoolConfig): string {
	const safe = (value: string) => value.replace(/[^a-zA-Z0-9_-]+/g, "-").replace(/^-+|-+$/g, "");
	return `${safe(pool.provider)}-${safe(pool.id)}`;
}
