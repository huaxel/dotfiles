import {
	BACKGROUND_CONTEXT,
	defineFacet,
	invalid,
	method,
	nul,
	obj,
	unknown,
} from "@earendil-works/pi-roam/v1";
import {
	DEFAULT_PROMPT_CACHE,
	ModelCatalog,
	ModelId,
	type ModelInfo,
	type ModelProviderInfo,
	ModelsRefreshedAt,
	PromptCache,
	messages as providersMessages,
} from "@earendil-works/pi-roam/v1/providers";
import { thingServer } from "@earendil-works/pi-roam/v1/server";
import { ModelDefinitions, ModelRows, modelRows, setPromptCache } from "@earendil-works/pi-roam/v1/server/providers";
import { OPENDESIGN_TYPE, OpendesignProviderKind } from "./contract.ts";
import {
	applyVisionOverride,
	loadCatalog,
	parseVisionOverrides,
	resolveApiKey,
	resolveBaseUrl,
	resolveCatalogTimeoutMs,
	selectModels,
} from "./lib.ts";
import {
	OPENDESIGN_MODEL_ENV,
	OPENDESIGN_VISION_MODELS_ENV,
	ROUTER_MODELS,
	type RouterChatModel,
} from "./models.ts";
import { opendesignPlugin } from "./plugin.ts";

interface CatalogState {
	readonly models: readonly RouterChatModel[];
	readonly rows: readonly ModelInfo[];
	readonly definitions: Readonly<Record<string, Record<string, unknown>>>;
	readonly catalog: ModelCatalog;
	readonly refreshedAt: ModelsRefreshedAt;
}

const INITIAL: CatalogState = {
	models: [],
	rows: [],
	definitions: {},
	catalog: { kind: "listed" },
	refreshedAt: { kind: "never" },
};

const OpenDesignCatalog = opendesignPlugin.local("catalog", {
	version: 1,
	params: {},
	members: {
		rows: ModelRows,
		catalog: ModelCatalog,
		refreshedAt: ModelsRefreshedAt,
		definition: method(obj({ model: ModelId }), unknown()),
		refresh: method(obj({}), nul()),
	},
});

const PromptCacheValue = opendesignPlugin.thingValue(OpendesignProviderKind, "prompt-cache", {
	version: 1,
	schema: PromptCache,
	empty: DEFAULT_PROMPT_CACHE,
});

function toModelRows(models: readonly RouterChatModel[]): ModelInfo[] {
	return models.map((model) => ({
		model: model.id,
		name: model.name,
		reasoning: model.reasoning,
		contextWindow: model.contextWindow,
		cost: { ...model.cost },
	}));
}

function toDefinitions(baseUrl: string, models: readonly RouterChatModel[]): Record<string, Record<string, unknown>> {
	const out: Record<string, Record<string, unknown>> = {};
	for (const model of models) {
		out[model.id] = {
			id: model.id,
			name: model.name,
			api: "openai-completions",
			provider: OPENDESIGN_TYPE,
			baseUrl,
			reasoning: model.reasoning,
			input: [...model.input],
			cost: { ...model.cost },
			contextWindow: model.contextWindow,
			maxTokens: model.maxTokens,
		};
	}
	return out;
}

function chosenModels(models: readonly RouterChatModel[], source: string, apiKey: string | undefined): RouterChatModel[] {
	const visionIds = parseVisionOverrides(process.env[OPENDESIGN_VISION_MODELS_ENV]);
	const requested = process.env[OPENDESIGN_MODEL_ENV];
	return selectModels(applyVisionOverride(models, visionIds), requested, {
		fallback: applyVisionOverride(ROUTER_MODELS, visionIds),
		allowUnlisted: source === "fallback" || !apiKey,
	});
}

async function fetchCatalog(
	apiKey: string | undefined,
	baseUrl: string,
	signal?: AbortSignal,
): Promise<CatalogState> {
	const catalog = await loadCatalog({ apiKey, baseUrl, timeoutMs: resolveCatalogTimeoutMs(), signal });
	const models = chosenModels(catalog.models, catalog.source, apiKey);
	const now = Date.now();
	return {
		models,
		rows: toModelRows(models),
		definitions: toDefinitions(baseUrl, models),
		catalog: models.length > 0 ? { kind: "listed" } : {
			kind: "failed",
			message: providersMessages.message("modelsUnlisted"),
			details: catalog.warning ?? "OpenDesign Router listed no models",
		},
		refreshedAt: catalog.source === "live" ? { kind: "refreshed", at: now } : { kind: "never" },
	};
}

export default defineFacet((host, self) => {
	const baseUrl = resolveBaseUrl();
	host.serve(OpenDesignCatalog, (_params, object) => {
		const state = object.writable<CatalogState>(INITIAL);

		const refresh = async (ctx: { readonly abortSignal?: AbortSignal }) => {
			const signals: AbortSignal[] = [AbortSignal.timeout(resolveCatalogTimeoutMs() + 5000)];
			if (ctx.abortSignal !== undefined) signals.push(ctx.abortSignal);
			const signal = signals.length === 1 ? signals[0]! : AbortSignal.any(signals);
			try {
				state.set(await fetchCatalog(resolveApiKey(), baseUrl, signal as AbortSignal));
			} catch (error) {
				const details = error instanceof Error ? error.message : String(error);
				state.set({
					models: [],
					rows: [],
					definitions: {},
					catalog: { kind: "failed", message: providersMessages.message("modelsUnlisted"), details },
					refreshedAt: { kind: "never" },
				});
				throw error;
			}
		};

		object.open(
			async (ctx) => {
				try {
					await refresh(ctx);
				} catch {
					// Catalog failure is reported as data on the provider.
				}
			},
			() => {},
		);

		const stateValue = object.derive([state], ([value]) => value);
		return {
			rows: modelRows(object, object.derive([stateValue], ([value]) => value.rows)),
			catalog: object.derive([stateValue], ([value]) => value.catalog),
			refreshedAt: object.derive([stateValue], ([value]) => value.refreshedAt),
			definition: async ({ model }: { model: string }) => state.value.definitions[model] ?? null,
			refresh: async () => {
				try {
					await refresh(BACKGROUND_CONTEXT);
				} catch (error) {
					const details = error instanceof Error ? error.message : String(error);
					throw invalid("args", `local.opendesign: refresh failed: ${details}`);
				}
				return null;
			},
		};
	});

	thingServer(host, OpendesignProviderKind, {
		values: [PromptCacheValue],
		implement: ({ thing, self: object }) => {
			const catalog = object.get(OpenDesignCatalog, {});
			const promptCache = PromptCacheValue.at(object, thing);
			return {
				info: object.derive(
					[catalog.catalog],
					([value]): ModelProviderInfo => ({
						providerType: OPENDESIGN_TYPE,
						providerName: "OpenDesign",
						method: "api_key",
						status: resolveApiKey() ? "signedIn" : "signInAgain",
						catalog: value,
					}),
				),
				models: object.list("models", catalog.rows).value,
				authorize: async () => {
					const apiKey = resolveApiKey();
					if (!apiKey) {
						throw invalid(
							"args",
							"local.opendesign: no OpenDesign key; set OPENDESIGN_API_KEY or add opendesign to ~/.pi/agent/auth.json",
						);
					}
					return { auth: { apiKey }, source: "OpenDesign Router" };
				},
				signInAgain: async () => {
					throw invalid(
						"args",
						"local.opendesign: add your router key to ~/.pi/agent/auth.json under opendesign or set OPENDESIGN_API_KEY",
					);
				},
				modelsRefreshedAt: object.derive([catalog.refreshedAt], ([value]) => value),
				refreshModels: (_args: Readonly<Record<string, never>>, ctx: never) => catalog.refresh({}, ctx),
				promptCache: promptCache.value,
				setPromptCache: (change: never, ctx: never) => setPromptCache(promptCache, change, ctx),
			};
		},
	});

	self.contribute(ModelDefinitions, [
		{
			kind: OpendesignProviderKind.name,
			definition: async (_thing: unknown, model: string, ctx: unknown) => {
				const catalog = await (
					ctx as {
						get: (object: unknown, params: unknown) => Promise<{
							definition: (args: unknown, ctx: unknown) => Promise<unknown>;
						}>;
					}
				).get(OpenDesignCatalog, {});
				return ((await catalog.definition({ model }, ctx)) ?? undefined) as never;
			},
		},
	]);
});
