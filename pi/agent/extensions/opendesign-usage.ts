/**
 * OpenDesign usage bar for the dynamic footer.
 *
 * The footer's quota bars are driven by
 * @juanbenjumea/pi-provider-usage-fetcher, which has no OpenDesign fetcher.
 * This extension registers one at runtime in the copy the footer actually
 * loads, so `opendesign` gets a usage bar without patching the published
 * package.
 *
 * Data source: the OpenDesign dashboard API, which is cookie-authenticated:
 *   GET https://amr-api.open-design.ai/api/v1/workspaces/current
 *   GET https://amr-api.open-design.ai/api/v1/workspaces/{id}/billing/snapshot
 * The billing snapshot's designPlanWindows carries the 5h and 7d credit windows.
 *
 * Credentials:
 * - OPENDESIGN_SESSION_COOKIE (or OPENDESIGN_QUOTA_COOKIE) env var
 * - quota-sessions.json under "opendesign": string or { cookie, workspaceId }
 * - OPENDESIGN_WORKSPACE_ID optional; otherwise /workspaces/current resolves it
 *
 * Usage:
 *   /opendesign-usage   show the current OpenDesign quota windows
 */
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export const OPENDESIGN_PROVIDER = "opendesign";
export const OPENDESIGN_API_ORIGIN = "https://amr-api.open-design.ai/api";
export const OPENDESIGN_DEFAULT_TIMEOUT_MS = 10_000;

export type OpenDesignWindowKind = "session" | "weekly";

export interface OpenDesignQuotaWindow {
  label: string;
  usedPercent: number;
  windowMinutes?: number;
  kind?: OpenDesignWindowKind;
  resetsIn?: string;
  resetsAt?: string | null;
}

export interface OpenDesignQuotaSnapshot {
  provider: string;
  windows: OpenDesignQuotaWindow[];
  error?: string;
  fetchedAt: number;
}

export interface OpenDesignUsageOptions {
  fetchImpl?: typeof fetch;
  env?: NodeJS.ProcessEnv;
  now?: () => number;
  agentDir?: string;
  timeoutMs?: number;
}

function asObject(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

function finiteNumber(value: unknown): number | undefined {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim()) {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return undefined;
}

function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(100, value));
}

function safeError(error: unknown): string {
  if (error instanceof Error) {
    if (error.name === "AbortError") return "timeout";
    return error.message || error.name;
  }
  return String(error);
}

function defaultAgentDir(env: NodeJS.ProcessEnv = process.env): string {
  return env.PI_CODING_AGENT_DIR?.trim() || join(homedir(), ".pi", "agent");
}

function resolveAuthValue(value: unknown, env: NodeJS.ProcessEnv): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  if (!trimmed || trimmed.startsWith("!")) return undefined;
  if (/^[A-Z][A-Z0-9_]*$/.test(trimmed)) return env[trimmed] || undefined;
  if (trimmed.startsWith("$$")) return trimmed.slice(1);
  if (trimmed.startsWith("$!")) return trimmed.slice(1);
  if (trimmed.startsWith("$")) {
    const name = trimmed.slice(1).replace(/^\{(.*)\}$/, "$1");
    return env[name] || undefined;
  }
  return trimmed;
}

function loadQuotaSessions(env: NodeJS.ProcessEnv, agentDir: string): Record<string, unknown> {
  const path = env.PI_QUOTA_SESSIONS_FILE?.trim() || join(agentDir, "quota-sessions.json");
  try {
    return JSON.parse(readFileSync(path, "utf8")) as Record<string, unknown>;
  } catch {
    return {};
  }
}

/** OpenDesign dashboard cookie from env or quota-sessions.json. */
export function resolveOpenDesignCookie(
  env: NodeJS.ProcessEnv = process.env,
  agentDir: string = defaultAgentDir(env),
): string | undefined {
  const envCookie = env.OPENDESIGN_SESSION_COOKIE?.trim() || env.OPENDESIGN_QUOTA_COOKIE?.trim();
  if (envCookie) return envCookie;
  const sessions = loadQuotaSessions(env, agentDir);
  const entry = sessions.opendesign;
  if (typeof entry === "string") return resolveAuthValue(entry, env);
  if (entry && typeof entry === "object") {
    return resolveAuthValue((entry as Record<string, unknown>).cookie, env);
  }
  return undefined;
}

/** OpenDesign workspace id from env or quota-sessions.json. */
export function resolveOpenDesignWorkspaceId(
  env: NodeJS.ProcessEnv = process.env,
  agentDir: string = defaultAgentDir(env),
): string | undefined {
  const envId = env.OPENDESIGN_WORKSPACE_ID?.trim();
  if (envId) return envId;
  const sessions = loadQuotaSessions(env, agentDir);
  const entry = sessions.opendesign;
  if (entry && typeof entry === "object") {
    return resolveAuthValue((entry as Record<string, unknown>).workspaceId, env);
  }
  return undefined;
}

function isoString(value: unknown): string | undefined {
  if (typeof value !== "string" || !value.trim()) return undefined;
  return Number.isFinite(Date.parse(value)) ? value : undefined;
}

function formatResetTime(iso: string, nowMs: number): string | undefined {
  const end = Date.parse(iso);
  if (!Number.isFinite(end)) return undefined;
  const ms = end - nowMs;
  if (ms <= 0) return "now";
  const minutes = Math.max(1, Math.ceil(ms / 60_000));
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.round(minutes / 60);
  if (hours < 48) return `${hours}h`;
  const days = Math.floor(hours / 24);
  const rest = hours % 24;
  return rest > 0 ? `${days}d${rest}h` : `${days}d`;
}

/** Convert a workspace dashboard response to normalized quota windows. */
export function parseOpenDesignDashboard(
  raw: unknown,
  fetchedAt: number = Date.now(),
): OpenDesignQuotaSnapshot {
  const body = asObject(raw);
  const items = Array.isArray(body?.designPlanWindows) ? body.designPlanWindows : [];
  const windows: OpenDesignQuotaWindow[] = [];
  for (const entry of items) {
    const item = asObject(entry);
    if (!item) continue;
    const kind = item.kind;
    if (kind !== "5h" && kind !== "7d") continue;
    const limit = finiteNumber(item.limitCredits);
    const remaining = finiteNumber(item.remainingCredits);
    if (limit === undefined || limit <= 0 || remaining === undefined) continue;
    const resetsAt = isoString(item.resetsAt);
    const resetsIn = resetsAt ? formatResetTime(resetsAt, fetchedAt) : undefined;
    windows.push({
      label: kind === "7d" ? "Week" : "5h",
      usedPercent: clampPercent(((limit - remaining) / limit) * 100),
      windowMinutes: kind === "7d" ? 10_080 : 300,
      kind: kind === "7d" ? "weekly" : "session",
      ...(resetsAt ? { resetsAt } : {}),
      ...(resetsIn ? { resetsIn } : {}),
    });
  }
  if (windows.length === 0) {
    return { provider: OPENDESIGN_PROVIDER, windows: [], error: "invalid-response", fetchedAt };
  }
  return { provider: OPENDESIGN_PROVIDER, windows, fetchedAt };
}

async function fetchJson(
  fetchImpl: typeof fetch,
  url: string,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchImpl(url, { ...init, redirect: "error", signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

/** Fetch OpenDesign dashboard quota. Returns null when no cookie is configured. */
export async function fetchOpenDesignUsage(
  options: OpenDesignUsageOptions = {},
): Promise<OpenDesignQuotaSnapshot | null> {
  const fetchedAt = options.now?.() ?? Date.now();
  const env = options.env ?? process.env;
  const cookie = resolveOpenDesignCookie(env, options.agentDir);
  if (!cookie) return null;
  const fetchImpl = options.fetchImpl ?? fetch;
  const timeoutMs = options.timeoutMs ?? OPENDESIGN_DEFAULT_TIMEOUT_MS;
  try {
    let workspaceId = resolveOpenDesignWorkspaceId(env, options.agentDir);
    if (!workspaceId) {
      const response = await fetchJson(
        fetchImpl,
        `${OPENDESIGN_API_ORIGIN}/v1/workspaces/current`,
        { headers: { accept: "application/json", cookie } },
        timeoutMs,
      );
      if (response.status === 401 || response.status === 403) {
        return { provider: OPENDESIGN_PROVIDER, windows: [], error: "auth-expired", fetchedAt };
      }
      if (!response.ok) {
        return { provider: OPENDESIGN_PROVIDER, windows: [], error: `HTTP ${response.status}`, fetchedAt };
      }
      const data = asObject(await response.json());
      const resolved = data?.workspaceId ?? data?.activeWorkspaceId;
      if (typeof resolved !== "string" || !resolved.trim()) {
        return { provider: OPENDESIGN_PROVIDER, windows: [], error: "workspace-not-found", fetchedAt };
      }
      workspaceId = resolved.trim();
    }
    const response = await fetchJson(
      fetchImpl,
      `${OPENDESIGN_API_ORIGIN}/v1/workspaces/${encodeURIComponent(workspaceId)}/billing/snapshot`,
      {
        headers: {
          accept: "application/json",
          cookie,
          "x-vela-workspace-id": workspaceId,
        },
      },
      timeoutMs,
    );
    if (response.status === 401 || response.status === 403) {
      return { provider: OPENDESIGN_PROVIDER, windows: [], error: "auth-expired", fetchedAt };
    }
    if (!response.ok) {
      return { provider: OPENDESIGN_PROVIDER, windows: [], error: `HTTP ${response.status}`, fetchedAt };
    }
    return parseOpenDesignDashboard(await response.json(), fetchedAt);
  } catch (error) {
    return { provider: OPENDESIGN_PROVIDER, windows: [], error: safeError(error), fetchedAt };
  }
}

/** Candidate paths for the usage-fetcher module the dynamic footer imports. */
export function dispatchModuleCandidates(env: NodeJS.ProcessEnv = process.env): string[] {
  const agent = defaultAgentDir(env);
  const footer = join(agent, "npm", "node_modules", "@juanbenjumea", "pi-dynamic-footer");
  const candidates: string[] = [];
  try {
    const requireFromFooter = createRequire(join(footer, "package.json"));
    candidates.push(requireFromFooter.resolve("@juanbenjumea/pi-provider-usage-fetcher/dispatch.ts"));
  } catch {
    // Fall through to the fixed paths below.
  }
  candidates.push(
    join(
      footer,
      "node_modules",
      "@juanbenjumea",
      "pi-provider-usage-fetcher",
      "dist",
      "lib",
      "provider",
      "dispatch.js",
    ),
    join(
      agent,
      "npm",
      "node_modules",
      "@juanbenjumea",
      "pi-provider-usage-fetcher",
      "dist",
      "lib",
      "provider",
      "dispatch.js",
    ),
  );
  return [...new Set(candidates)].filter((path) => existsSync(path));
}

/** Register the OpenDesign fetcher in the usage-fetcher copy the footer loads. */
export async function patchFooterUsageProvider(
  fetchImpl?: typeof fetch,
  env: NodeJS.ProcessEnv = process.env,
): Promise<boolean> {
  let patched = false;
  for (const path of dispatchModuleCandidates(env)) {
    try {
      const module = (await import(pathToFileURL(path).href)) as {
        PROVIDER_MAP?: Record<string, string>;
        PROVIDER_FETCHERS?: Record<string, (options?: unknown) => Promise<OpenDesignQuotaSnapshot | null>>;
      };
      if (!module.PROVIDER_MAP || !module.PROVIDER_FETCHERS) continue;
      module.PROVIDER_MAP[OPENDESIGN_PROVIDER] = OPENDESIGN_PROVIDER;
      module.PROVIDER_MAP["open-design"] = OPENDESIGN_PROVIDER;
      module.PROVIDER_FETCHERS[OPENDESIGN_PROVIDER] = (options) =>
        fetchOpenDesignUsage({
          ...(options as OpenDesignUsageOptions | undefined),
          fetchImpl: (options as OpenDesignUsageOptions | undefined)?.fetchImpl ?? fetchImpl,
          env,
        });
      patched = true;
    } catch {
      // A missing or incompatible package must not break the extension.
    }
  }
  return patched;
}

/** One-line summary for the /opendesign-usage command. */
export function formatOpenDesignUsage(snapshot: OpenDesignQuotaSnapshot | null): string {
  if (!snapshot) {
    return "OpenDesign usage unavailable: no dashboard cookie (set quota-sessions.json opendesign.cookie or OPENDESIGN_SESSION_COOKIE).";
  }
  if (snapshot.error) return `OpenDesign usage unavailable: ${snapshot.error}`;
  const lines = ["OpenDesign"];
  for (const window of snapshot.windows) {
    const reset = window.resetsIn ? ` (resets ${window.resetsIn})` : "";
    lines.push(`${window.label}: ${Math.round(window.usedPercent)}% used${reset}`);
  }
  return lines.join("\n");
}

export interface OpenDesignUsageDeps {
  fetch?: typeof fetch;
  env?: NodeJS.ProcessEnv;
  now?: () => number;
  agentDir?: string;
  timeoutMs?: number;
}

export function createOpenDesignUsageExtension(deps: OpenDesignUsageDeps = {}) {
  return async function opendesignUsage(pi: ExtensionAPI): Promise<void> {
    await patchFooterUsageProvider(deps.fetch, deps.env);
    pi.registerCommand("opendesign-usage", {
      description: "Show OpenDesign quota windows",
      handler: async (_args, ctx) => {
        const snapshot = await fetchOpenDesignUsage({
          fetchImpl: deps.fetch,
          env: deps.env,
          now: deps.now,
          agentDir: deps.agentDir,
          timeoutMs: deps.timeoutMs,
        });
        ctx.ui.notify(formatOpenDesignUsage(snapshot), snapshot?.error ? "warning" : "info");
      },
    });
  };
}

export default createOpenDesignUsageExtension();
