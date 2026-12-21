import { constant, defineFacet, invalid } from "@earendil-works/pi-roam/v1";
import { DEFAULT_PROMPT_CACHE, type ModelsRefreshedAt, PromptCache } from "@earendil-works/pi-roam/v1/providers";
import { thingServer } from "@earendil-works/pi-roam/v1/server";
import { ModelDefinitions, ModelRows, modelRows, setPromptCache } from "@earendil-works/pi-roam/v1/server/providers";
import { VIBE_MODEL_INFOS, VIBE_MODELS, VIBE_TYPE, VibeProviderKind } from "./contract.ts";
import { vibePlugin } from "./plugin.ts";

const PromptCacheValue = vibePlugin.thingValue(VibeProviderKind, "prompt-cache", {
	version: 1,
	schema: PromptCache,
	empty: DEFAULT_PROMPT_CACHE,
});
const VibeModelRows = vibePlugin.local("model-rows", { version: 1, params: {}, members: { rows: ModelRows } });

export default defineFacet((host, self) => {
	host.serve(VibeModelRows, (_params, object) => ({ rows: modelRows(object, constant(VIBE_MODEL_INFOS)) }));
	thingServer(host, VibeProviderKind, {
		values: [PromptCacheValue],
		implement: ({ thing, self: object }) => {
			const promptCache = PromptCacheValue.at(object, thing);
			return {
				info: constant({
					providerType: VIBE_TYPE,
					providerName: "Mistral Vibe",
					method: "api_key" as const,
					status: "signedIn" as const,
					catalog: { kind: "listed" as const },
				}),
				models: object.list("models", object.get(VibeModelRows, {}).rows).value,
				authorize: async () => ({ auth: { apiKey: "external-process" }, source: "Mistral Vibe CLI" }),
				signInAgain: async () => {
					throw invalid("args", "local.vibe: sign in with `vibe --setup`");
				},
				modelsRefreshedAt: constant<ModelsRefreshedAt>({ kind: "none" }),
				refreshModels: async () => {
					throw invalid("args", "local.vibe: its models are fixed");
				},
				promptCache: promptCache.value,
				setPromptCache: (change, ctx) => setPromptCache(promptCache, change, ctx),
			};
		},
	});
	self.contribute(ModelDefinitions, [
		{ kind: VibeProviderKind.name, definition: async (_thing, model) => VIBE_MODELS.find(({ id }) => id === model) },
	]);
});
