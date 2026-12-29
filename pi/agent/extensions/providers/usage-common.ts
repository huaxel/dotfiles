import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

export function asObject(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined;
}

export function finiteNumber(value: unknown): number | undefined {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim()) {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return undefined;
}

export function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(100, value));
}

export function safeError(error: unknown): string {
  if (error instanceof Error) {
    if (error.name === "AbortError") return "timeout";
    return error.message || error.name;
  }
  return String(error);
}

export function defaultAgentDir(env: NodeJS.ProcessEnv = process.env): string {
  return env.PI_CODING_AGENT_DIR?.trim() || join(homedir(), ".pi", "agent");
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

/** Register a provider fetcher in the usage-fetcher copy the footer loads. */
export async function patchFooterUsageProviderFor(
  provider: string,
  fetcher: (options?: unknown) => Promise<unknown>,
  env: NodeJS.ProcessEnv = process.env,
  aliases: readonly string[] = [],
): Promise<boolean> {
  let patched = false;
  for (const path of dispatchModuleCandidates(env)) {
    try {
      const module = (await import(pathToFileURL(path).href)) as {
        PROVIDER_MAP?: Record<string, string>;
        PROVIDER_FETCHERS?: Record<string, (options?: unknown) => Promise<unknown>>;
      };
      if (!module.PROVIDER_MAP || !module.PROVIDER_FETCHERS) continue;
      module.PROVIDER_MAP[provider] = provider;
      for (const alias of aliases) module.PROVIDER_MAP[alias] = provider;
      module.PROVIDER_FETCHERS[provider] = fetcher;
      patched = true;
    } catch {
      // A missing or incompatible package must not break the extension.
    }
  }
  return patched;
}
