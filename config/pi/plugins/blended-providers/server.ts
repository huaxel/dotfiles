import { constant, defineFacet, invalid } from "@earendil-works/pi-roam/v1";
import {
	DEFAULT_PROMPT_CACHE,
	type ModelId,
	type ModelInfo,
	type ModelProviderInfo,
	ModelsRefreshedAt,
	PromptCache,
} from "@earendil-works/pi-roam/v1/providers";
import { thingServer } from "@earendil-works/pi-roam/v1/server";
import { ModelDefinitions, ModelRows, modelRows, setPromptCache } from "@earendil-works/pi-roam/v1/server/providers";
import { POOL_KINDS } from "./contract.ts";
import { blendedPlugin } from "./plugin.ts";

const ZERO_COST = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
const NO_REFRESH: ModelsRefreshedAt = { kind: "none" };

const POOL_VALUES = POOL_KINDS.map(({ pool, Kind }) => ({
	pool,
	Kind,
	rows: blendedPlugin.local(`model-rows-${pool.id.replace(/[^a-zA-Z0-9_-]+/g, "-")}`, {
		version: 1,
		params: {},
		members: { rows: ModelRows },
	}),
	promptCache: blendedPlugin.thingValue(Kind, `prompt-cache-${pool.id.replace(/[^a-zA-Z0-9_-]+/g, "-")}`, {
		version: 1,
		schema: PromptCache,
		empty: DEFAULT_PROMPT_CACHE,
	}),
}));

export default defineFacet((host, self) => {
	for (const [index, entry] of POOL_VALUES.entries()) {
		const { pool, Kind, rows: PoolRows, promptCache: PromptCacheValue } = entry;
		const typeId = POOL_KINDS[index]!.typeId;
		const info: ModelInfo[] = [
			{
				model: pool.id as ModelId,
				name: pool.name,
				reasoning: pool.thinkingLevels !== undefined || true,
				contextWindow: pool.contextWindow,
				cost: ZERO_COST,
			},
		];
		host.serve(PoolRows, (_params, object) => ({ rows: modelRows(object, constant(info)) }));
		thingServer(host, Kind, {
			values: [PromptCacheValue],
			implement: ({ thing, self: object }) => {
				const promptCache = PromptCacheValue.at(object, thing);
				return {
					info: constant<ModelProviderInfo>({
						providerType: typeId,
						providerName: pool.provider === "blended" ? "Blended" : pool.provider,
						method: "api_key",
						status: "signedIn",
						catalog: { kind: "listed" },
					}),
					models: object.list("models", object.get(PoolRows, {}).rows).value,
					authorize: async () => ({ auth: { apiKey: "blended" }, source: "Blended pool router" }),
					signInAgain: async () => {
						throw invalid("args", "local.blended: edit blended-providers.json to change candidates");
					},
					modelsRefreshedAt: constant(NO_REFRESH),
					refreshModels: async () => {
						throw invalid("args", "local.blended: its candidates are fixed by config");
					},
					promptCache: promptCache.value,
					setPromptCache: (change, ctx) => setPromptCache(promptCache, change, ctx),
				};
			},
		});
	}

	self.contribute(
		ModelDefinitions,
		POOL_KINDS.map(({ pool, typeId, Kind }) => ({
			kind: Kind.name,
			definition: async (_thing: unknown, model: string) => {
				if (model !== pool.id) return undefined;
				return {
					id: pool.id,
					name: pool.name,
					api: "openai-completions",
					provider: typeId,
					baseUrl: "http://blended.invalid/v1",
					reasoning: true,
					input: [...pool.input],
					cost: { ...ZERO_COST },
					contextWindow: pool.contextWindow,
					maxTokens: pool.maxTokens,
				} as never;
			},
		})),
	);
});
