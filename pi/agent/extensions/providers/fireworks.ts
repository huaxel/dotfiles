/**
 * Fireworks (Nexus) provider for Pi.
 *
 * Pi already ships the Fireworks provider with its catalog, base URL and API.
 * Nexus keeps the account's API key in the OS keychain and prints it with
 * `nexus key export`; overriding only `apiKey` keeps the built-in models and
 * resolves the key on each request instead of copying the secret into
 * auth.json or models.json. The key rotates near its expiry, so a literal
 * stored key would go stale.
 *
 * Registration is skipped when the Nexus launcher is not installed, so hosts
 * without Nexus keep Pi's built-in FIREWORKS_API_KEY environment auth.
 */
import { accessSync, constants } from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export const FIREWORKS_PROVIDER = "fireworks";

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
  return `!${JSON.stringify(launcher)} key export`;
}

export default function fireworksProvider(pi: ExtensionAPI): void {
  const apiKey = nexusKeyCommand();
  if (!apiKey) return;
  pi.registerProvider(FIREWORKS_PROVIDER, { apiKey });
}
