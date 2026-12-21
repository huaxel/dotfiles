import type { OpenCodeGoDashboardUsage, OpenCodeGoUsageResult } from "./types.ts";
export interface FetchUsageApiOptions {
    /** Abort timeout in ms (default 10_000). */
    timeoutMs?: number;
    /** Fetch implementation override (tests). Defaults to global fetch. */
    fetchImpl?: typeof fetch;
    /** Clock override (tests). Defaults to Date.now(). */
    now?: () => number;
}
export declare const USAGE_API_URL = "https://opencode.ai/zen/go/v1/usage";
/**
 * Parse the usage API JSON response into the shared usage-window shape.
 * A window is emitted whenever `percent` is a finite number; `resetsAt` is
 * converted to a relative reset-in-seconds value. Never throws.
 */
export declare function parseUsageApiJson(raw: unknown, now?: number): OpenCodeGoDashboardUsage;
/**
 * Fetch usage for one OpenCode Go subscription via the official API.
 * Never throws — failures become `{ error }` results. A 401 maps to
 * "auth-expired" to match the legacy dashboard fetch semantics.
 */
export declare function fetchUsageApi(apiKey: string, options?: FetchUsageApiOptions): Promise<OpenCodeGoUsageResult>;
