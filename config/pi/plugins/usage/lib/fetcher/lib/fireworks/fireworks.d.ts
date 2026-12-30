import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare const FIREWORKS_GATEWAY_URL = "https://api.fireworks.ai";
export declare const FIREWORKS_PROVIDER = "fireworks";
export interface FireworksFetchOptions extends QuotaFetchOptions {
    env?: NodeJS.ProcessEnv;
    now?: () => number;
    home?: string;
    agentDir?: string;
    nexusBinary?: string;
    baseUrl?: string;
}
/** Fireworks API key from caller, env, auth.json, or Nexus's stored key. */
export declare function resolveFireworksKey(options?: FireworksFetchOptions): Promise<string | undefined>;
/** Parse the Nexus plan usage response. Pure. */
export declare function parseFireworksPlanUsage(raw: unknown, fetchedAt?: number): QuotaSnapshot;
/** Fetch Fireworks Nexus plan usage. Never throws. */
export declare function fetchFireworksUsage(options?: FireworksFetchOptions): Promise<QuotaSnapshot>;
