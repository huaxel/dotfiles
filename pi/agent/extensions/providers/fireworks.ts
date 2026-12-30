/**
 * Fireworks (Nexus) provider for Pi.
 *
 * Pi already ships the Fireworks provider with its catalog, base URL and API.
 * Nexus keeps the account's API key in the OS keychain and prints it with
 * `nexus key export`; overriding only `apiKey` keeps the built-in models and
 * resolves the key per request instead of copying the secret into auth.json or
 * models.json.
 *
 * The key is a 7-day SSO key. `nexus key export` only reads the stored key, so
 * it never renews itself: once the key lapses, every request fails with 401
 * until `nexus login` mints a new one. `nexus status` shows that expiry, but
 * nobody reads it daily, so the session-start notice below says it when the
 * lapse is close enough to act on.
 *
 * `--stored-only` is what Nexus's own harness integrations run
 * (`keyExportArgv`): it keeps a keychain read from repairing its Node
 * dependencies with `npm install` inside Pi's request path.
 *
 * Registration is skipped when the Nexus launcher is not installed, so hosts
 * without Nexus keep Pi's built-in FIREWORKS_API_KEY environment auth.
 */
import { accessSync, constants, readFileSync } from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export const FIREWORKS_PROVIDER = "fireworks";

/** Warn this long before the stored key lapses. */
export const EXPIRY_WARNING_MS = 48 * 60 * 60 * 1000;

const HOUR_MS = 60 * 60 * 1000;

export function nexusLauncher(home: string = os.homedir()): string | undefined {
  const launcher = path.join(home, ".local", "bin", "nexus");
  try {
    accessSync(launcher, constants.X_OK);
    return launcher;
  } catch {
    return undefined;
  }
}

export function nexusKeyCommand(home: string = os.homedir()): string | undefined {
  const launcher = nexusLauncher(home);
  if (!launcher) return undefined;
  // apiKey values run through a shell; quote the path in case HOME has spaces.
  return `!${JSON.stringify(launcher)} key export --stored-only`;
}

/**
 * `expiresAt` of the key Nexus minted on this machine, from its own state file.
 * Undefined when Nexus never wrote one, or when the file is unreadable or
 * shaped differently than expected.
 */
export function readKeyExpiry(home: string = os.homedir()): Date | undefined {
  try {
    const raw = readFileSync(path.join(home, ".nexus", "minted-key.json"), "utf8");
    const parsed: unknown = JSON.parse(raw);
    if (typeof parsed !== "object" || parsed === null) return undefined;
    const expiresAt = (parsed as { expiresAt?: unknown }).expiresAt;
    if (typeof expiresAt !== "string") return undefined;
    const at = new Date(expiresAt);
    return Number.isNaN(at.getTime()) ? undefined : at;
  } catch {
    return undefined;
  }
}

/** The notice to show, or undefined when the key is missing, far from expiry, or unknown. */
export function expiryWarning(expiresAt: Date | undefined, now: number = Date.now()): string | undefined {
  if (!expiresAt) return undefined;
  const remaining = expiresAt.getTime() - now;
  if (remaining <= 0) {
    return "Fireworks key has expired. Run `nexus login` to mint a new one, then restart Pi.";
  }
  if (remaining > EXPIRY_WARNING_MS) return undefined;
  const hours = Math.max(1, Math.round(remaining / HOUR_MS));
  return `Fireworks key expires in ${hours}h. Run \`nexus login\` to renew it.`;
}

export default function fireworksProvider(pi: ExtensionAPI): void {
  const apiKey = nexusKeyCommand();
  if (!apiKey) return;
  pi.registerProvider(FIREWORKS_PROVIDER, { apiKey });

  pi.on("session_start", (_event, ctx) => {
    const warning = expiryWarning(readKeyExpiry());
    if (warning) ctx.ui.notify(warning, "warning");
  });
}
