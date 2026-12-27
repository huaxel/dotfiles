import { obj } from "@earendil-works/pi-roam/v1";
import { type ModelId, ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { vibePlugin } from "./plugin.ts";

export const VIBE_TYPE = "vibe" as ProviderTypeId;
export const VIBE_API = "vibe-acp";
export const VIBE_BASE_URL = "process://vibe-acp";
const cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };

function thinkingMap(levels: readonly string[]) {
	const supported = new Set(levels);
	const map: Record<string, string | null> = {};
	for (const level of ["off", "minimal", "low", "medium", "high", "xhigh", "max"]) {
		map[level] = supported.has(level) ? level : null;
	}
	return map;
}

function model(id: string, name: string, levels: readonly string[]) {
	return {
		id,
		name,
		api: VIBE_API,
		provider: VIBE_TYPE,
		baseUrl: VIBE_BASE_URL,
		reasoning: true,
		input: ["text"],
		cost,
		contextWindow: 400_000,
		maxTokens: 32_000,
		thinkingLevelMap: thinkingMap(levels),
	};
}

export const VIBE_MODELS = [
	model("mistral-large-4-0", "Mistral Large 4 (Vibe)", ["low", "medium", "high"]),
	model("mistral-5-0-flash", "Mistral 5 Flash (Preview) (Vibe)", ["low", "high", "max"]),
	model("mistral-5-0-nano", "Mistral 5 Nano (Preview) (Vibe)", ["low", "high", "max"]),
	model("zai-glm-5-3", "GLM 5.3 (Mistral Hosted) (Vibe)", ["low", "high", "max"]),
	model("zai-glm-5-3-flash", "GLM 5.3 Flash (Mistral Hosted) (Vibe)", ["low", "high", "max"]),
	model("deepseek-v4-1-flash-1017", "DeepSeek V4.1 Flash (Mistral Hosted) (Vibe)", ["off", "low", "high", "max"]),
];

export const VIBE_MODEL_INFOS = VIBE_MODELS.map(({ id, name, reasoning, contextWindow, cost }) => ({
	model: id as ModelId,
	name,
	reasoning,
	contextWindow,
	cost,
}));

export const VibeProviderKind = vibePlugin.thing("vibe", {
	implements: ModelProvider,
	version: 1,
	seed: { name: "Mistral Vibe", input: {} },
	input: obj({}),
	ticks: {},
});
