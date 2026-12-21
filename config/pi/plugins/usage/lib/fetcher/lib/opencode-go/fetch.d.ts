import type { OpenCodeGoUsageResult } from "./types.ts";
export type { OpenCodeGoUsageResult };
export interface FetchDashboardUsageOptions {
    /** Abort timeout in ms (default 10_000). */
    timeoutMs?: number;
    /** User-Agent header (default: a desktop Firefox UA used by the dashboards). */
    userAgent?: string;
    /** Fetch implementation override (tests). Defaults to global fetch. */
    fetchImpl?: typeof fetch;
}
export declare const DEFAULT_USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Gecko/20100101 Firefox/148.0";
/**
 * Fetch and parse usage for one OpenCode Go workspace.
 * Never throws — failures become `{ error }` results.
 */
export declare function fetchDashboardUsage(workspaceId: string, authCookie: string, options?: FetchDashboardUsageOptions): Promise<OpenCodeGoUsageResult>;
