/**
 * Tarka inference provider for Pi.
 *
 * Registers Tarka's OpenAI-compatible endpoint and its tool-capable chat
 * catalog. The dedicated API key is stored in Pi's auth.json under "tarka"
 * (created with `tarka keys create --label pi-extension --scope inference`),
 * so no secret lives in this extension or models.json.
 *
 * Per the Tarka docs (https://tarkahq.com/docs/inference/api-access/):
 * - use the canonical https://tarka.rest/v1 endpoint;
 * - on 429 honor Retry-After, and back off on transient 5xx;
 * - never replay interrupted streams automatically.
 *
 * Pi can configure provider-level retries globally, but the local settings
 * disable them. This provider injects bounded retries for its own requests by
 * passing maxRetries to pi-ai's built-in retryProviderRequest, which honors
 * Retry-After and uses exponential backoff with jitter.
 */
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import {
  type Api,
  openAICompletionsApi,
  type Model,
  type SimpleStreamOptions,
  type TranscriptContext,
  type AssistantMessageEventStream,
} from "@earendil-works/pi-ai/compat";

export const TARKA_PROVIDER = "tarka";
export const TARKA_BASE_URL = "https://tarka.rest/v1";

/**
 * Bounded retries for transient Tarka 429/5xx gateway failures. The seat
 * gateway returns 429 with Retry-After=1s while its queue is full, so 10
 * retries ride out ~10-15s bursts; longer saturation still surfaces to Pi.
 */
export const TARKA_PROVIDER_MAX_RETRIES = 10;
export const TARKA_PROVIDER_MAX_RETRY_DELAY_MS = 60_000;

/**
 * Tarka serves several OpenAI-compatible upstreams behind one URL. Verified
 * against https://tarka.rest/v1: max_tokens is accepted, reasoning_effort is
 * supported on models that declare it, developer-role messages are not used,
 * and streaming with stream_options.include_usage returns final usage.
 */
export const TARKA_COMPAT = {
  supportsDeveloperRole: false,
  supportsReasoningEffort: true,
  maxTokensField: "max_tokens",
} as const;

/** Pi thinking levels -> DeepSeek's advertised reasoning_effort values. */
export const TARKA_REASONING_LEVELS = {
  off: "none",
  minimal: "low",
  low: "low",
  medium: "high",
  high: "high",
  xhigh: "max",
  max: "max",
} as const;

function chatModel(
  id: string,
  name: string,
  contextWindow: number,
  maxTokens: number,
  input: number,
  output: number,
  cacheRead: number,
  reasoning = false,
) {
  return {
    type: "chat" as const,
    id,
    name,
    reasoning,
    input: ["text" as const],
    cost: { input, output, cacheRead, cacheWrite: 0 },
    contextWindow,
    maxTokens,
    compat: { ...TARKA_COMPAT },
    ...(reasoning ? { thinkingLevelMap: { ...TARKA_REASONING_LEVELS } } : {}),
  };
}

/**
 * Active, streaming, tool-capable chat models from `tarka models`.
 * Prices are USD per million tokens (Tarka microcents/M divided by 1e8).
 */
export const TARKA_MODELS = [
  chatModel("deepseek-v4.1-flash", "DeepSeek V4.1 Flash", 1048576, 393216, 0.03, 0.12, 0.004, true),
  chatModel("glm-5.3-flash", "GLM-5.3 Flash", 1048576, 32768, 0.1485, 0.495, 0.0297),
  chatModel("glm-5.3-flash-eu", "GLM-5.3 Flash (EU)", 1048576, 32768, 0.1485, 0.495, 0.0297),
  chatModel("glm-5.3", "GLM-5.3", 1048576, 32768, 1.375, 4.4, 0.264),
  chatModel("kimi-k3", "Kimi K3", 1048576, 32768, 2.97, 14.85, 0.297),
  chatModel("amazon-ergo", "Amazon Ergo", 262144, 32768, 0.75, 2.5, 0.025),
  chatModel("inkling-2-mini", "Inkling 2 Mini", 262144, 32768, 0, 0, 0),
];

export function tarkaStreamOptions(options: SimpleStreamOptions = {}): SimpleStreamOptions {
  return {
    ...options,
    maxRetries: Math.max(options.maxRetries ?? 0, TARKA_PROVIDER_MAX_RETRIES),
    maxRetryDelayMs: options.maxRetryDelayMs ?? TARKA_PROVIDER_MAX_RETRY_DELAY_MS,
  };
}

/**
 * Tarka streams reasoning in a `reasoning` field but rejects a replayed
 * assistant `reasoning` field with 400 unsupported_model_request. DeepSeek
 * expects the transcript to carry it as `reasoning_content`.
 */
export function normalizeTarkaPayload<T extends { messages?: unknown[] }>(params: T): T {
  if (!Array.isArray(params.messages)) return params;
  for (const message of params.messages) {
    if (!message || typeof message !== "object") continue;
    const record = message as Record<string, unknown>;
    if (record.role !== "assistant") continue;
    if (record.reasoning !== undefined && record.reasoning_content === undefined) {
      record.reasoning_content = record.reasoning;
    }
    if (record.reasoning !== undefined) delete record.reasoning;
    if (record.reasoning_text !== undefined && record.reasoning_content === undefined) {
      record.reasoning_content = record.reasoning_text;
    }
    if (record.reasoning_text !== undefined) delete record.reasoning_text;
  }
  return params;
}

/**
 * Tarka Unlimited seat keys (tk_live_plan_…) cover only DeepSeek V4.1 Flash
 * and never fall back to PAYG. Sources, in order: the TARKA_PLAN_KEY env var
 * (documented mechanism), then the `tarka-seat` entry in Pi's auth.json.
 */
export const TARKA_SEAT_MODEL = "deepseek-v4.1-flash";

/**
 * Under upstream saturation the seat queue can exhaust its 45s wait window and
 * fail with 403 key_access_unavailable. Retry that specific response a bounded
 * number of times before surfacing it; the response is never converted.
 */
export const TARKA_SEAT_403_RETRY_DELAYS_MS = [3_000, 10_000];

export function makeSeatRetryFetch(
  inner: typeof fetch,
  retryDelaysMs: readonly number[] = TARKA_SEAT_403_RETRY_DELAYS_MS,
): typeof fetch {
  const rebuild = (response: Response, body: string) =>
    new Response(body, {
      status: response.status,
      statusText: response.statusText,
      headers: response.headers,
    });
  return async (input, init) => {
    let response = await inner(input, init);
    if (response.status !== 403) return response;
    let body = await response.text();
    if (!body.includes("key_access_unavailable")) return rebuild(response, body);
    for (const delayMs of retryDelaysMs) {
      if (init?.signal?.aborted) break;
      await new Promise((resolve) => setTimeout(resolve, delayMs));
      response = await inner(input, init);
      if (response.status !== 403) return response;
      const retryBody = await response.text();
      if (!retryBody.includes("key_access_unavailable")) return rebuild(response, retryBody);
      body = retryBody;
    }
    return rebuild(response, body);
  };
}

export function seatKeyFromAuth(auth: unknown): string | undefined {
  const entry = (auth as Record<string, unknown> | undefined)?.["tarka-seat"];
  if (typeof entry === "string") return entry;
  if (entry && typeof entry === "object" && typeof (entry as { key?: unknown }).key === "string") {
    return (entry as { key: string }).key;
  }
  return undefined;
}

export function resolveTarkaSeatKey(env: NodeJS.ProcessEnv = process.env): string | undefined {
  const fromEnv = env.TARKA_PLAN_KEY?.trim();
  if (fromEnv) return fromEnv;
  try {
    const dir = env.PI_CODING_AGENT_DIR || path.join(os.homedir(), ".pi", "agent");
    const auth = JSON.parse(fs.readFileSync(path.join(dir, "auth.json"), "utf8"));
    return seatKeyFromAuth(auth);
  } catch {
    return undefined;
  }
}

export function streamTarka(
  model: Model<Api>,
  context: TranscriptContext,
  options: SimpleStreamOptions = {},
): AssistantMessageEventStream {
  const opts = tarkaStreamOptions(options);
  // Seat requests never switch to PAYG, so when a seat key exists it must be
  // used as-is for the covered model; never fall back to the PAYG key.
  if (model.id === TARKA_SEAT_MODEL) {
    const seatKey = resolveTarkaSeatKey();
    if (seatKey) {
      opts.apiKey = seatKey;
      opts.fetch = opts.fetch ? makeSeatRetryFetch(opts.fetch) : makeSeatRetryFetch(globalThis.fetch);
    }
  }
  const onPayload = opts.onPayload;
  opts.onPayload = async (params, requestModel) => {
    const next = (await onPayload?.(params, requestModel)) ?? params;
    return normalizeTarkaPayload(next as { messages?: unknown[] }) as typeof next;
  };
  return openAICompletionsApi().streamSimple(model, context, opts);
}

export default function tarkaProvider(pi: ExtensionAPI): void {
  pi.registerProvider(TARKA_PROVIDER, {
    name: "Tarka",
    baseUrl: TARKA_BASE_URL,
    api: "openai-completions",
    models: TARKA_MODELS,
    streamSimple: streamTarka,
  });
}
