import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const DEFAULT_IDLE_WARN_SECONDS = 600;
const DEFAULT_MIN_TOKENS = 20_000;

function envNumber(name: string, fallback: number): number {
  const raw = process.env[name];
  if (raw === undefined || raw.trim() === "") return fallback;
  const parsed = Number(raw);
  return Number.isFinite(parsed) && parsed >= 0 ? parsed : fallback;
}

function disabled(): boolean {
  return process.env.PI_CACHE_GUARD_DISABLE === "1";
}

function minTokens(): number {
  return envNumber("PI_CACHE_GUARD_MIN_TOKENS", DEFAULT_MIN_TOKENS);
}

function idleWarnMs(): number {
  return envNumber("PI_CACHE_GUARD_IDLE_WARN_SECONDS", DEFAULT_IDLE_WARN_SECONDS) * 1000;
}

function contextTokens(ctx: ExtensionContext): number | null {
  try {
    const usage = ctx.getContextUsage?.();
    return typeof usage?.tokens === "number" && Number.isFinite(usage.tokens) ? usage.tokens : null;
  } catch {
    return null;
  }
}

function formatTokens(tokens: number): string {
  if (tokens >= 1_000_000) return `${(tokens / 1_000_000).toFixed(1)}M`;
  if (tokens >= 1_000) return `${Math.round(tokens / 1_000)}K`;
  return String(Math.round(tokens));
}

function freshCost(tokens: number, model: unknown): string | null {
  const cost = (model as { cost?: { input?: number; cacheRead?: number } } | undefined)?.cost;
  if (!cost || typeof cost.input !== "number") return null;
  const cacheRead = typeof cost.cacheRead === "number" ? cost.cacheRead : 0;
  const extra = (tokens * Math.max(0, cost.input - cacheRead)) / 1_000_000;
  if (!Number.isFinite(extra) || extra <= 0) return null;
  return extra >= 0.01 ? `~$${extra.toFixed(2)}` : `~$${extra.toFixed(4)}`;
}

function hashText(text: string): string {
  let hash = 5381;
  for (let i = 0; i < text.length; i++) hash = ((hash << 5) + hash + text.charCodeAt(i)) | 0;
  return String(hash);
}

function lastAssistantTimestamp(ctx: ExtensionContext): number | null {
  let entries: unknown;
  try {
    entries = ctx.sessionManager?.getBranch?.();
  } catch {
    return null;
  }
  if (!Array.isArray(entries)) return null;
  for (let i = entries.length - 1; i >= 0; i--) {
    const entry = entries[i] as {
      type?: string;
      timestamp?: string;
      message?: { role?: string; timestamp?: number };
    };
    if (entry?.type !== "message" || entry.message?.role !== "assistant") continue;
    const ts = Number(entry.message.timestamp) || Date.parse(entry.timestamp ?? "");
    if (Number.isFinite(ts)) return ts;
  }
  return null;
}

export default function cacheGuard(pi: ExtensionAPI): void {
  let lastAssistantAt: number | null = null;
  let lastSystemHash: string | null = null;
  let lastToolsHash: string | null = null;

  const notify = (ctx: ExtensionContext, message: string, type: "info" | "warning" = "warning") => {
    if (disabled()) return;
    ctx.ui.notify(`cache-guard: ${message}`, type);
  };

  pi.on("session_start", (_event, ctx) => {
    lastSystemHash = null;
    lastToolsHash = null;
    lastAssistantAt = lastAssistantTimestamp(ctx);
  });

  pi.on("session_tree", (_event, ctx) => {
    lastSystemHash = null;
    lastToolsHash = null;
    lastAssistantAt = lastAssistantTimestamp(ctx);
  });

  pi.on("agent_settled", () => {
    lastAssistantAt = Date.now();
  });

  pi.on("model_select", (event, ctx) => {
    if (disabled() || !event.previousModel) return;
    const tokens = contextTokens(ctx);
    if (tokens === null || tokens < minTokens()) return;
    const prev = `${event.previousModel.provider}/${event.previousModel.id}`;
    const next = `${event.model.provider}/${event.model.id}`;
    if (prev === next) return;
    const cost = freshCost(tokens, event.model);
    notify(
      ctx,
      `Model switch ${prev} -> ${next} mid-session will miss the prompt cache; ~${formatTokens(tokens)} tokens${cost ? ` (${cost})` : ""} will be re-billed fresh. Start a new session to avoid it.`,
    );
  });

  pi.on("thinking_level_select", (event, ctx) => {
    if (disabled() || event.previousLevel === undefined || event.previousLevel === event.level) return;
    const tokens = contextTokens(ctx);
    if (tokens === null || tokens < minTokens()) return;
    const cost = freshCost(tokens, ctx.model);
    notify(
      ctx,
      `Thinking level ${event.previousLevel} -> ${event.level} mid-session will miss the prompt cache; ~${formatTokens(tokens)} tokens${cost ? ` (${cost})` : ""} will be re-billed fresh.`,
    );
  });

  pi.on("before_agent_start", (event, ctx) => {
    const systemPrompt =
      typeof event.systemPrompt === "string" ? event.systemPrompt : (ctx.getSystemPrompt?.() ?? "");
    const selectedTools = event.systemPromptOptions?.selectedTools;
    const activeTools =
      selectedTools ?? (typeof pi.getActiveTools === "function" ? pi.getActiveTools() : []) ?? [];
    const tools = [...activeTools].sort().join(",");
    const systemHash = hashText(systemPrompt);
    const toolsHash = hashText(tools);
    if (lastSystemHash !== null && lastToolsHash !== null) {
      const tokens = contextTokens(ctx);
      const changes: string[] = [];
      if (systemHash !== lastSystemHash) changes.push("system prompt");
      if (toolsHash !== lastToolsHash) changes.push("active tools");
      if (changes.length > 0 && tokens !== null && tokens >= minTokens()) {
        const cost = freshCost(tokens, ctx.model);
        notify(
          ctx,
          `${changes.join(" and ")} changed mid-session; the next request will miss the prompt cache and re-bill ~${formatTokens(tokens)} tokens${cost ? ` (${cost})` : ""} fresh.`,
        );
      }
    }
    lastSystemHash = systemHash;
    lastToolsHash = toolsHash;
  });

  pi.on("input", (event, ctx) => {
    if (disabled()) return;
    if (event.source === "extension") return;
    if (typeof event.text === "string" && event.text.startsWith("/")) return;
    if (lastAssistantAt === null) return;
    const gap = Date.now() - lastAssistantAt;
    if (gap < idleWarnMs()) return;
    const tokens = contextTokens(ctx);
    if (tokens === null || tokens < minTokens()) return;
    const minutes = Math.round(gap / 60_000);
    const cost = freshCost(tokens, ctx.model);
    lastAssistantAt = Date.now();
    notify(
      ctx,
      `Prompt cache likely cold after ${minutes}m idle; resuming will re-prefill ~${formatTokens(tokens)} tokens${cost ? ` (${cost})` : ""} fresh. Consider a new session with a handoff after long breaks.`,
    );
  });

  pi.on("cache_warming_decision", (event, ctx) => {
    if (event.action === "warm") return undefined;
    if (disabled() || process.env.PI_CACHE_GUARD_WARM === "0") return undefined;
    const tokens = contextTokens(ctx);
    const threshold = envNumber("PI_CACHE_GUARD_WARM_MIN_TOKENS", 100_000);
    if (tokens === null || tokens < threshold) return undefined;
    return { action: "warm" };
  });

  pi.on("session_before_compact", (event, ctx) => {
    if (disabled()) return;
    const prep = event.preparation as { tokensBefore?: number } | undefined;
    const tokens = typeof prep?.tokensBefore === "number" ? prep.tokensBefore : contextTokens(ctx);
    if (tokens === null || tokens === undefined || tokens < minTokens()) return;
    const cost = freshCost(tokens, ctx.model);
    notify(
      ctx,
      `Compaction will re-read ~${formatTokens(tokens)} tokens fresh (Pi summarization does not reuse the session prefix)${cost ? `, ${cost}` : ""}.`,
      "info",
    );
  });
}
