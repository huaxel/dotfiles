import type { QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
export declare const OPENFERENCE_USAGE_URL = "https://openference.com/api/user/me";
export interface FetchOpenferenceUsageOptions {
    /** Abort timeout in ms (default 10_000). */
    timeoutMs?: number;
    /** Fetch implementation override for tests. */
    fetchImpl?: typeof fetch;
    /** Clock override for tests. */
    now?: () => number;
}
/** Parse a successful `GET /api/user/me` response into footer windows. */
export declare function parseOpenferenceUsage(raw: unknown, now?: number): QuotaWindow[];
/** Fetch Openference's authenticated usage endpoint. Never throws. */
export declare function fetchOpenferenceUsage(apiKey?: string, options?: FetchOpenferenceUsageOptions): Promise<QuotaSnapshot>;
