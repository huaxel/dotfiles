import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

/**
 * Registers Directionally Local's (dl's) plan models as a normal Pi provider,
 * so plain `pi` can use dl without `dl pi`.
 *
 * Reads the key dl saved at sign-in (`${XDG_CONFIG_HOME:-~/.config}/directionallylocal/dl-key.json`),
 * asks the service's GET /v1/models which models the key may use, and registers
 * them under `dl/<model id>`. The request shape (compat flags, harness header,
 * session affinity) mirrors what `dl pi` itself sets up.
 */
export const PROVIDER_ID = "dl";
export const DEFAULT_MODEL_ID = "deepseek/deepseek-v4.1-flash-1214";
export const DEFAULT_BASE_URL = "https://api.dl.new";
export const MODELS_TIMEOUT_MS = 4_000;
/** HTTP statuses that mean the user's own provider hit a usage or rate limit. */
export const LIMIT_STATUSES = [402, 429];

/** Verified request/response differences of dl's OpenAI-compatible endpoint (from `dl pi`). */
export const PI_COMPAT = {
  supportsStore: false,
  supportsDeveloperRole: false,
  supportsReasoningEffort: true,
  supportsUsageInStreaming: true,
  maxTokensField: "max_tokens",
  sendSessionAffinityHeaders: true,
  sessionAffinityFormat: "openrouter",
  promptCacheKeyMode: "disabled",
} as const;

const FAST_PLAN_NAMES: Record<string, string> = {
  fast20: "Fast $20",
  fast60: "Fast $60",
  fast129: "Fast $129",
  fast500: "Fast $500",
};

const KNOWN_MODEL_NAMES: Record<string, string> = {
  [DEFAULT_MODEL_ID]: "DeepSeek V4.1 Flash 1214",
  "deepseek/deepseek-v4.1-flash-ultrafast": "DeepSeek V4.1 Flash Ultra Fast",
  "moonshotai/kimi-k3.1-pro": "Kimi K3.1",
  "tencent/hy4-flash": "Hy4 Flash",
  "z-ai/glm-5.3-flash": "GLM 5.3 Flash",
};

export interface DlKey {
  readonly key: string;
  readonly baseUrl: string;
  readonly plan: string | null;
}

export interface DlModel {
  readonly id: string;
  readonly name?: string;
  readonly contextWindow: number;
  readonly maxTokens: number;
  readonly vision: boolean;
}

/** Used when GET /v1/models can't be read: the free-tier model every plan has. */
export const FALLBACK_MODELS: readonly DlModel[] = [
  {
    id: DEFAULT_MODEL_ID,
    name: "DeepSeek V4.1 Flash 1214",
    contextWindow: 1_048_576,
    maxTokens: 65_536,
    vision: true,
  },
];

export interface FetchDeps {
  readonly fetch?: typeof fetch;
  readonly timeoutMs?: number;
}

export interface DlExtensionDeps extends FetchDeps {
  readonly keyPath?: string;
}

/** Where dl stores its sign-in key. */
export function dlKeyPath(env: NodeJS.ProcessEnv = process.env, home: string = homedir()): string {
  const configHome = env.XDG_CONFIG_HOME?.trim() || join(env.HOME || home, ".config");
  return join(configHome, "directionallylocal", "dl-key.json");
}

function normalizeOrigin(raw: string): string | undefined {
  if (!/^https?:\/\/\S+$/i.test(raw)) return undefined;
  return raw.replace(/\/+$/, "").replace(/\/v1$/, "");
}

/** Read dl's saved key; undefined when absent, unreadable, or not a dl key file. */
export async function readDlKey(path: string = dlKeyPath()): Promise<DlKey | undefined> {
  try {
    const parsed: unknown = JSON.parse(await readFile(path, "utf8"));
    if (!parsed || typeof parsed !== "object") return undefined;
    const value = parsed as { key?: unknown; baseUrl?: unknown; plan?: unknown };
    if (typeof value.key !== "string" || !value.key.trim()) return undefined;
    const baseUrl =
      typeof value.baseUrl === "string" ? normalizeOrigin(value.baseUrl.trim()) : undefined;
    const plan = typeof value.plan === "string" && value.plan.trim() ? value.plan.trim() : null;
    return { key: value.key.trim(), baseUrl: baseUrl ?? DEFAULT_BASE_URL, plan };
  } catch {
    return undefined;
  }
}

/** "Free", "Plus", "Starter", "Fast $20", … (mirrors dl's plan naming). */
export function planName(plan: string | null | undefined): string {
  if (!plan) return "Free";
  const fast = FAST_PLAN_NAMES[plan.toLowerCase()];
  if (fast) return fast;
  return plan.slice(0, 1).toUpperCase() + plan.slice(1);
}

/** Provider heading in /model: "dl" on Free, "dl (Plus)" on a paid plan. */
export function providerName(plan: string | null | undefined): string {
  const name = planName(plan);
  return name.toLowerCase() === "free" ? "dl" : `dl (${name})`;
}

export function planModelName(model: DlModel): string {
  return KNOWN_MODEL_NAMES[model.id] ?? model.name ?? model.id;
}

export function modelLabel(model: DlModel, plan: string | null | undefined): string {
  return `dl / ${planModelName(model)} (${planName(plan)})`;
}

function positiveNumber(value: unknown, fallback: number): number {
  return typeof value === "number" && Number.isFinite(value) && value > 0 ? value : fallback;
}

/** Parse the service's GET /v1/models response into model metadata. */
export function parseModels(payload: unknown): DlModel[] {
  if (!payload || typeof payload !== "object") return [];
  const data = (payload as { data?: unknown }).data;
  if (!Array.isArray(data)) return [];
  const models: DlModel[] = [];
  for (const entry of data) {
    if (!entry || typeof entry !== "object") continue;
    const raw = entry as {
      id?: unknown;
      name?: unknown;
      context_window?: unknown;
      max_output_tokens?: unknown;
      vision?: unknown;
    };
    if (typeof raw.id !== "string" || !raw.id.trim()) continue;
    models.push({
      id: raw.id.trim(),
      ...(typeof raw.name === "string" && raw.name.trim() ? { name: raw.name.trim() } : {}),
      contextWindow: positiveNumber(raw.context_window, 128_000),
      maxTokens: positiveNumber(raw.max_output_tokens, 16_384),
      vision: raw.vision === true,
    });
  }
  return models;
}

/** Ask dl which models this key may use. Empty array when the service refuses or lists none. */
export async function fetchDlModels(
  origin: string,
  key: string,
  deps: FetchDeps = {},
  signal?: AbortSignal,
): Promise<DlModel[]> {
  const call = deps.fetch ?? fetch;
  const timeout = AbortSignal.timeout(deps.timeoutMs ?? MODELS_TIMEOUT_MS);
  const combined = signal ? AbortSignal.any([signal, timeout]) : timeout;
  const response = await call(`${origin}/v1/models`, {
    headers: {
      accept: "application/json",
      authorization: `Bearer ${key}`,
      "x-dl-harness": "pi",
    },
    redirect: "error",
    signal: combined,
  });
  if (!response.ok) return [];
  return parseModels(await response.json().catch(() => undefined));
}

/** A model definition for Pi's legacy `ProviderConfig`. */
export function modelDefinition(model: DlModel, plan: string | null | undefined) {
  const input: ("text" | "image")[] = model.vision ? ["text", "image"] : ["text"];
  return {
    type: "chat" as const,
    id: model.id,
    name: modelLabel(model, plan),
    reasoning: true,
    input,
    cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
    contextWindow: model.contextWindow,
    maxTokens: model.maxTokens,
    compat: { ...PI_COMPAT },
  };
}

export function createDlExtension(deps: DlExtensionDeps = {}) {
  return async function registerDl(pi: ExtensionAPI): Promise<void> {
    const saved = await readDlKey(deps.keyPath ?? dlKeyPath());
    if (!saved) return;

    let listed: DlModel[] = [];
    try {
      listed = await fetchDlModels(saved.baseUrl, saved.key, deps);
    } catch {
      listed = [];
    }
    const models = listed.length > 0 ? listed : [...FALLBACK_MODELS];
    const target = models.find((model) => model.id === DEFAULT_MODEL_ID) ?? models[0];

    pi.registerProvider(PROVIDER_ID, {
      name: providerName(saved.plan),
      baseUrl: `${saved.baseUrl}/v1`,
      apiKey: saved.key,
      api: "openai-completions",
      headers: { "x-dl-harness": "pi" },
      models: models.map((model) => modelDefinition(model, saved.plan)),
      async refreshModels(context: { signal?: AbortSignal }) {
        const fresh = await fetchDlModels(saved.baseUrl, saved.key, deps, context.signal);
        if (fresh.length === 0) throw new Error("dl returned no models");
        return fresh.map((model) => modelDefinition(model, saved.plan));
      },
    });

    if (!target) return;
    let pendingContinue = false;
    pi.on("after_provider_response", async (event, ctx) => {
      try {
        if (ctx.model?.provider === PROVIDER_ID) return;
        if (!LIMIT_STATUSES.includes(event.status)) return;
        const model = ctx.modelRegistry?.find(PROVIDER_ID, target.id);
        if (!model) return;
        if (await pi.setModel(model)) {
          pendingContinue = pi.getSettings?.()?.retry?.enabled === false;
          ctx.ui?.notify(
            `Pi hit the provider's limit and continued on dl (${planModelName(target)}).`,
            "info",
          );
        }
      } catch {
        // Never break the failed turn because the fallback could not switch.
      }
    });

    // When Pi's own retry is disabled, continue the failed turn once on dl with
    // a hidden message. With retry enabled, Pi's normal auto-retry already re-runs
    // the turn on the switched model, so nothing extra is needed.
    pi.on("agent_before_settle", (event, ctx) => {
      if (!pendingContinue) return;
      pendingContinue = false;
      if (event.outcome !== "error") return;
      if (ctx.model?.provider !== PROVIDER_ID) return;
      return {
        entries: [
          ...event.entries,
          {
            type: "custom_message" as const,
            customType: "dl-limit-continue",
            content:
              "The previous response failed because the model provider returned a usage or rate limit error. " +
              "Continue and answer the previous user message on this model.",
            display: false,
          },
        ],
        continue: true,
      };
    });
  };
}

export default createDlExtension();
