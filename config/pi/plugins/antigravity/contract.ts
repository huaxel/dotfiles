import { obj } from "@earendil-works/pi-roam/v1";
import { type ModelId, ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { antigravityPlugin } from "./plugin.ts";

export const AGY_TYPE = "antigravity" as ProviderTypeId;
export const AGY_API = "agy-provider";
export const AGY_BASE_URL = "agy-provider://antigravity";

export const AGY_ENTRIES = [
	{ full: "gemini-4-neon", id: "gemini-4-neon", efforts: ["low", "medium", "high", "xhigh"] },
	{ full: "gemini-4-hydrogen", id: "gemini-4-hydrogen", efforts: ["low", "medium", "high", "xhigh"] },
	{ full: "gemini-4-carbon", id: "gemini-4-carbon", efforts: ["low", "medium", "high"] },
	{ full: "claude-opus-5-5", id: "claude-opus-5-5", efforts: ["low", "medium", "high"] },
	{ full: "claude-sonnet-5-5", id: "claude-sonnet-5-5", efforts: ["low", "medium", "high"] },
] as const;

const cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };

function definition(entry: (typeof AGY_ENTRIES)[number]) {
	const map: Record<string, string> = {};
	for (const level of entry.efforts) map[level] = level;
	return {
		id: entry.id,
		name: entry.full,
		api: AGY_API,
		provider: AGY_TYPE,
		baseUrl: AGY_BASE_URL,
		reasoning: true,
		input: ["text", "image"],
		cost,
		contextWindow: 1_000_000,
		maxTokens: 65_536,
		thinkingLevelMap: map,
	};
}

export const AGY_MODELS = AGY_ENTRIES.map(definition);

export const AGY_MODEL_INFOS = AGY_MODELS.map(({ id, name, reasoning, contextWindow, cost }) => ({
	model: id as ModelId,
	name,
	reasoning,
	contextWindow,
	cost,
}));

export const AntigravityProviderKind = antigravityPlugin.thing("antigravity", {
	implements: ModelProvider,
	version: 1,
	seed: { name: "Antigravity", input: {} },
	input: obj({}),
	ticks: {},
});
