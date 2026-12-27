import type { JsonValue } from "@earendil-works/pi-roam/v1";
import type { ModelId } from "@earendil-works/pi-roam/v1/providers";

export interface LlamaCatalogModel {
	id?: unknown;
	tags?: unknown;
	architecture?: { input_modalities?: unknown; output_modalities?: unknown };
	meta?: { n_ctx?: unknown; n_ctx_train?: unknown };
	context_length?: unknown;
	status?: { args?: unknown };
}

function stringList(value: unknown): string[] {
	return Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];
}

function positive(value: unknown): number | undefined {
	return typeof value === "number" && Number.isFinite(value) && value > 0 ? value : undefined;
}

function configuredContextWindow(model: LlamaCatalogModel): number | undefined {
	const args = stringList(model.status?.args);
	for (let i = 0; i < args.length - 1; i += 1) {
		if (!["--ctx-size", "-c", "-ctx"].includes(args[i]!)) continue;
		const value = positive(Number(args[i + 1]));
		if (value) return value;
	}
	return undefined;
}

function contextWindowOf(model: LlamaCatalogModel): number {
	return (
		positive(model.meta?.n_ctx) ??
		configuredContextWindow(model) ??
		positive(model.meta?.n_ctx_train) ??
		positive(model.context_length) ??
		128000
	);
}

function isEmbeddingModel(model: LlamaCatalogModel): boolean {
	if (stringList(model.tags).includes("embedding")) return true;
	const args = stringList(model.status?.args);
	return args.includes("--embeddings") || args.includes("--embedding");
}

function isChatModel(model: LlamaCatalogModel): boolean {
	if (isEmbeddingModel(model)) return false;
	const tags = stringList(model.tags);
	if (tags.includes("decision")) return false;
	const outputs = stringList(model.architecture?.output_modalities);
	return outputs.length === 0 || outputs.includes("text");
}

export interface RouterModel {
	id: string;
	name: string;
	reasoning: boolean;
	input: ("text" | "image")[];
	contextWindow: number;
	maxTokens: number;
	cost: { input: number; output: number; cacheRead: number; cacheWrite: number };
	compat: {
		supportsStore: boolean;
		supportsUsageInStreaming: boolean;
		supportsStrictMode: boolean;
		maxTokensField: "max_tokens";
		supportsReasoningEffort: boolean;
	};
}

export function chatModelsFromRouter(payload: unknown): RouterModel[] {
	const data = (payload as { data?: unknown } | null)?.data;
	if (!Array.isArray(data)) return [];
	const models: RouterModel[] = [];
	for (const raw of data) {
		if (typeof raw !== "object" || raw === null) continue;
		const model = raw as LlamaCatalogModel;
		if (typeof model.id !== "string" || !model.id) continue;
		if (!isChatModel(model)) continue;
		const contextWindow = contextWindowOf(model);
		const image = stringList(model.architecture?.input_modalities).includes("image");
		models.push({
			id: model.id,
			name: model.id,
			reasoning: false,
			input: image ? ["text", "image"] : ["text"],
			contextWindow,
			maxTokens: contextWindow,
			cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
			compat: {
				supportsStore: false,
				supportsUsageInStreaming: true,
				supportsStrictMode: false,
				maxTokensField: "max_tokens",
				supportsReasoningEffort: false,
			},
		});
	}
	return models;
}

export function toModelRows(models: readonly RouterModel[]) {
	return models.map((model) => ({
		model: model.id as ModelId,
		name: model.name,
		reasoning: model.reasoning,
		contextWindow: model.contextWindow,
		cost: { ...model.cost },
	}));
}

export function toDefinitions(
	serverId: string,
	typeId: string,
	baseUrl: string,
	models: readonly RouterModel[],
): Record<string, JsonValue> {
	const out: Record<string, JsonValue> = {};
	for (const model of models) {
		out[model.id] = {
			id: model.id,
			name: model.name,
			api: "openai-completions",
			provider: typeId,
			baseUrl,
			reasoning: model.reasoning,
			input: [...model.input],
			cost: { ...model.cost },
			contextWindow: model.contextWindow,
			maxTokens: model.maxTokens,
			compat: { ...model.compat },
		};
	}
	return out;
}
