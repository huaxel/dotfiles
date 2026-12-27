import { constant, obj } from "@earendil-works/pi-roam/v1";
import { type ModelId, ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { claudeCodePlugin } from "./plugin.ts";

export const CLAUDE_CODE_TYPE = "claude-code" as ProviderTypeId;
export const CLAUDE_CODE_API = "claude-code-stream-json";

const cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
const thinking = { low: "low", medium: "medium", high: "high", xhigh: "xhigh", max: "max" };

export const CLAUDE_MODELS = [
	{
		id: "default",
		name: "Default (Claude Code)",
		api: CLAUDE_CODE_API,
		provider: CLAUDE_CODE_TYPE,
		baseUrl: "process://claude-code",
		reasoning: true,
		input: ["text", "image"],
		cost,
		contextWindow: 1_000_000,
		maxTokens: 64_000,
		thinkingLevelMap: thinking,
	},
	{
		id: "claude-opus-5-5",
		name: "Claude Opus 5.5 (Claude Code)",
		api: CLAUDE_CODE_API,
		provider: CLAUDE_CODE_TYPE,
		baseUrl: "process://claude-code",
		reasoning: true,
		input: ["text", "image"],
		cost,
		contextWindow: 1_000_000,
		maxTokens: 64_000,
		thinkingLevelMap: thinking,
	},
	{
		id: "claude-fable-5-1",
		name: "Claude Fable 5.1 (Claude Code)",
		api: CLAUDE_CODE_API,
		provider: CLAUDE_CODE_TYPE,
		baseUrl: "process://claude-code",
		reasoning: true,
		input: ["text", "image"],
		cost,
		contextWindow: 1_000_000,
		maxTokens: 64_000,
		thinkingLevelMap: thinking,
	},
	{
		id: "claude-sonnet-5",
		name: "Claude Sonnet 5 (Claude Code)",
		api: CLAUDE_CODE_API,
		provider: CLAUDE_CODE_TYPE,
		baseUrl: "process://claude-code",
		reasoning: true,
		input: ["text", "image"],
		cost,
		contextWindow: 200_000,
		maxTokens: 64_000,
		thinkingLevelMap: thinking,
	},
	{
		id: "claude-haiku-4-5-20251001",
		name: "Claude Haiku 4.5 (Claude Code)",
		api: CLAUDE_CODE_API,
		provider: CLAUDE_CODE_TYPE,
		baseUrl: "process://claude-code",
		reasoning: false,
		input: ["text", "image"],
		cost,
		contextWindow: 200_000,
		maxTokens: 64_000,
	},
];

export const CLAUDE_MODEL_INFOS = CLAUDE_MODELS.map(({ id, name, reasoning, contextWindow, cost }) => ({
	model: id as ModelId,
	name,
	reasoning,
	contextWindow,
	cost,
}));

export const ClaudeCodeProviderKind = claudeCodePlugin.thing("claude", {
	implements: ModelProvider,
	version: 1,
	seed: { name: "Claude Code", input: {} },
	input: obj({}),
	ticks: {},
});
