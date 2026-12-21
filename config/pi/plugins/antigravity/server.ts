import { constant, defineFacet, invalid } from "@earendil-works/pi-roam/v1";
import { DEFAULT_PROMPT_CACHE, type ModelsRefreshedAt, PromptCache } from "@earendil-works/pi-roam/v1/providers";
import { thingServer } from "@earendil-works/pi-roam/v1/server";
import { ModelDefinitions, ModelRows, modelRows, setPromptCache } from "@earendil-works/pi-roam/v1/server/providers";
import { AGY_MODEL_INFOS, AGY_MODELS, AGY_TYPE, AntigravityProviderKind } from "./contract.ts";
import { antigravityPlugin } from "./plugin.ts";

const PromptCacheValue = antigravityPlugin.thingValue(AntigravityProviderKind, "prompt-cache", {
	version: 1,
	schema: PromptCache,
	empty: DEFAULT_PROMPT_CACHE,
});
const AgyModelRows = antigravityPlugin.local("model-rows", { version: 1, params: {}, members: { rows: ModelRows } });

export default defineFacet((host, self) => {
	host.serve(AgyModelRows, (_params, object) => ({ rows: modelRows(object, constant(AGY_MODEL_INFOS)) }));
	thingServer(host, AntigravityProviderKind, {
		values: [PromptCacheValue],
		implement: ({ thing, self: object }) => {
			const promptCache = PromptCacheValue.at(object, thing);
			return {
				info: constant({
					providerType: AGY_TYPE,
					providerName: "Antigravity",
					method: "api_key" as const,
					status: "signedIn" as const,
					catalog: { kind: "listed" as const },
				}),
				models: object.list("models", object.get(AgyModelRows, {}).rows).value,
				authorize: async () => ({ auth: { apiKey: "not-used" }, source: "Antigravity CLI" }),
				signInAgain: async () => {
					throw invalid("args", "local.antigravity: sign in with the agy CLI");
				},
				modelsRefreshedAt: constant<ModelsRefreshedAt>({ kind: "none" }),
				refreshModels: async () => {
					throw invalid("args", "local.antigravity: its models are fixed");
				},
				promptCache: promptCache.value,
				setPromptCache: (change, ctx) => setPromptCache(promptCache, change, ctx),
			};
		},
	});
	self.contribute(ModelDefinitions, [
		{
			kind: AntigravityProviderKind.name,
			definition: async (_thing, model) => AGY_MODELS.find(({ id }) => id === model),
		},
	]);
});
