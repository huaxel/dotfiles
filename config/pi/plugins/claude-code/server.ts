import { constant, defineFacet, invalid, type JsonValue } from "@earendil-works/pi-roam/v1";
import { DEFAULT_PROMPT_CACHE, type ModelsRefreshedAt, PromptCache } from "@earendil-works/pi-roam/v1/providers";
import { thingServer } from "@earendil-works/pi-roam/v1/server";
import { ModelDefinitions, ModelRows, modelRows, setPromptCache } from "@earendil-works/pi-roam/v1/server/providers";
import {
	CLAUDE_CODE_TYPE,
	CLAUDE_MODEL_INFOS,
	CLAUDE_MODELS,
	ClaudeCodeProviderKind,
} from "./contract.ts";
import { claudeCodePlugin } from "./plugin.ts";

const PromptCacheValue = claudeCodePlugin.thingValue(ClaudeCodeProviderKind, "prompt-cache", {
	version: 1,
	schema: PromptCache,
	empty: DEFAULT_PROMPT_CACHE,
});

const ClaudeModelRows = claudeCodePlugin.local("model-rows", { version: 1, params: {}, members: { rows: ModelRows } });

export default defineFacet((host, self) => {
	host.serve(ClaudeModelRows, (_params, object) => ({ rows: modelRows(object, constant(CLAUDE_MODEL_INFOS)) }));
	thingServer(host, ClaudeCodeProviderKind, {
		values: [PromptCacheValue],
		implement: ({ thing, self: object }) => {
			const promptCache = PromptCacheValue.at(object, thing);
			return {
				info: constant({
					providerType: CLAUDE_CODE_TYPE,
					providerName: "Claude Code",
					method: "oauth" as const,
					status: "signedIn" as const,
					catalog: { kind: "listed" as const },
				}),
				models: object.list("models", object.get(ClaudeModelRows, {}).rows).value,
				authorize: async () => ({ auth: { apiKey: "external-process" }, source: "Claude Code CLI" }),
				signInAgain: async () => {
					throw invalid("args", "local.claude-code: sign in with the Claude Code CLI (`claude auth login`)");
				},
				modelsRefreshedAt: constant<ModelsRefreshedAt>({ kind: "none" }),
				refreshModels: async () => {
					throw invalid("args", "local.claude-code: its models are fixed");
				},
				promptCache: promptCache.value,
				setPromptCache: (change, ctx) => setPromptCache(promptCache, change, ctx),
			};
		},
	});
	self.contribute(ModelDefinitions, [
		{
			kind: ClaudeCodeProviderKind.name,
			// Model definitions are JSON by construction; the union of entries with and
			// without thinkingLevelMap is widened by the registry's JsonValue contract.
			definition: async (_thing, model) =>
				CLAUDE_MODELS.find(({ id }) => id === model) as unknown as JsonValue | undefined,
		},
	]);
});
