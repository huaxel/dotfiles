import {
	BACKGROUND_CONTEXT,
	constant,
	defineFacet,
	epochNow,
	invalid,
	method,
	nul,
	obj,
	str,
	type JsonValue,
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
import {
	ModelDefinitions,
	ModelRows,
	modelRows,
	setPromptCache,
} from "@earendil-works/pi-roam/v1/server/providers";
import { LLAMA_KINDS, LLAMA_SERVERS } from "./contract.ts";
import type { LlamaServer } from "./config.ts";
import { llamaServersPlugin } from "./plugin.ts";
import { chatModelsFromRouter, toDefinitions, toModelRows, type RouterModel } from "./lib/models.ts";

type CatalogState = {
	readonly models: ModelInfo[];
	readonly definitions: Readonly<Record<string, JsonValue>>;
	readonly catalog: ModelCatalog;
	readonly refreshedAt: ModelsRefreshedAt;
};

const INITIAL: CatalogState = {
	models: [],
	definitions: {},
	catalog: { kind: "listed" },
	refreshedAt: { kind: "never" },
};

const LlamaServerCatalog = llamaServersPlugin.local("catalog", {
	version: 1,
	params: { server: str() },
	members: {
		rows: ModelRows,
		catalog: ModelCatalog,
		refreshedAt: ModelsRefreshedAt,
		definition: method(obj({ model: ModelId }), unknown()),
		refresh: method(obj({}), nul()),
	},
});

const PROMPT_CACHE = LLAMA_KINDS.map(({ server, typeId, Kind }) => ({
	server,
	typeId,
	Kind,
	PromptCacheValue: llamaServersPlugin.thingValue(Kind, `prompt-cache-${server.id}`, {
		version: 1,
		schema: PromptCache,
		empty: DEFAULT_PROMPT_CACHE,
	}),
}));

async function fetchRouter(server: LlamaServer, signal: AbortSignal): Promise<RouterModel[]> {
	const response = await fetch(`${server.url}/v1/models`, {
		headers: { Authorization: `Bearer ${server.apiKey ?? "local"}` },
		signal,
	});
	if (!response.ok) throw new Error(`${server.url}: GET /v1/models returned HTTP ${response.status}`);
	return chatModelsFromRouter(await response.json());
}

export default defineFacet((host, self) => {
	host.serve(LlamaServerCatalog, ({ server: serverId }, object) => {
		const server = LLAMA_SERVERS.find((candidate) => candidate.id === serverId);
		if (server === undefined) throw invalid("args", `local.llama-servers: unknown server ${serverId}`);
		const kind = LLAMA_KINDS.find((candidate) => candidate.server.id === serverId)!;
		const state = object.writable<CatalogState>(INITIAL);

		const refresh = async (ctx: { readonly abortSignal?: AbortSignal }) => {
			const signals: AbortSignal[] = [AbortSignal.timeout(8000)];
			if (ctx.abortSignal !== undefined) signals.push(ctx.abortSignal);
			const signal = signals.length === 1 ? signals[0]! : AbortSignal.any(signals);
			try {
				const models = await fetchRouter(server, signal as AbortSignal);
				const baseUrl = `${server.url}/v1`;
				state.set({
					models: toModelRows(models),
					definitions: toDefinitions(server.id, kind.typeId, baseUrl, models),
					catalog: { kind: "listed" },
					refreshedAt: { kind: "refreshed", at: epochNow() },
				});
			} catch (error) {
				const details = error instanceof Error ? error.message : String(error);
				state.set({
					models: [],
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
			rows: modelRows(
				object,
				object.derive([stateValue], ([value]) => value.models),
			),
			catalog: object.derive([stateValue], ([value]) => value.catalog),
			refreshedAt: object.derive([stateValue], ([value]) => value.refreshedAt),
			definition: async ({ model }: { model: string }) => state.value.definitions[model] ?? null,
			refresh: async () => {
				try {
					await refresh(BACKGROUND_CONTEXT);
				} catch (error) {
					const details = error instanceof Error ? error.message : String(error);
					throw invalid("args", `local.llama-servers: refresh failed: ${details}`);
				}
				return null;
			},
		};
	});

	for (const { server, typeId, Kind, PromptCacheValue } of PROMPT_CACHE) {
		thingServer(host, Kind, {
			values: [PromptCacheValue],
			implement: ({ thing, self: object }) => {
				const catalog = object.get(LlamaServerCatalog, { server: server.id });
				const promptCache = PromptCacheValue.at(object, thing);
				return {
					info: object.derive(
						[catalog.catalog],
						([value]): ModelProviderInfo => ({
							providerType: typeId,
							providerName: server.name,
							method: "api_key",
							status: "signedIn",
							catalog: value,
						}),
					),
					models: object.list("models", catalog.rows).value,
					authorize: async () => ({
						auth: { apiKey: server.apiKey ?? "local" },
						source: "llama.cpp router",
					}),
					signInAgain: async () => {
						throw invalid("args", "local.llama-servers: edit llama-servers.json to change a router's URL or key");
					},
					modelsRefreshedAt: object.derive([catalog.refreshedAt], ([value]) => value),
					refreshModels: (_args, ctx) => catalog.refresh({}, ctx),
					promptCache: promptCache.value,
					setPromptCache: (change, ctx) => setPromptCache(promptCache, change, ctx),
				};
			},
		});
	}

	self.contribute(
		ModelDefinitions,
		LLAMA_KINDS.map(({ server, Kind }) => ({
			kind: Kind.name,
			definition: async (_thing: unknown, model: string, ctx: unknown) => {
				const catalog = await (ctx as { get: (object: unknown, params: unknown) => Promise<{ definition: (args: unknown, ctx: unknown) => Promise<unknown> }> }).get(
					LlamaServerCatalog,
					{ server: server.id },
				);
				return ((await catalog.definition({ model }, ctx)) ?? undefined) as never;
			},
		})),
	);
});
