import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare const ANTIGRAVITY_PROVIDER = "antigravity";
export declare const ANTIGRAVITY_USAGE_ARGS: readonly ["--output-format", "json", "-p", "/usage"];
export interface AntigravityFetchOptions extends QuotaFetchOptions {
    /** Override the agy executable for tests or custom installs. */
    agyBinary?: string;
    env?: NodeJS.ProcessEnv;
    now?: () => number;
}
/** Parse the JSON envelope emitted by `agy --output-format json -p /usage`. Pure. */
export declare function parseAntigravityUsage(raw: unknown, fetchedAt?: number): QuotaSnapshot;
/** Parse raw CLI stdout, including a JSON line mixed with other output. */
export declare function parseAntigravityOutput(output: string, fetchedAt?: number): QuotaSnapshot;
/** Fetch Antigravity quota through the local CLI. Never throws. */
export declare function fetchAntigravityUsage(options?: AntigravityFetchOptions): Promise<QuotaSnapshot>;
