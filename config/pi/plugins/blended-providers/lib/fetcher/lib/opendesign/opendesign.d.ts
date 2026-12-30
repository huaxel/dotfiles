import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare const OPENDESIGN_PROVIDER = "opendesign";
export declare const OPENDESIGN_API_ORIGIN = "https://amr-api.open-design.ai/api";
export declare const OPENDESIGN_DEFAULT_TIMEOUT_MS = 10000;
export interface FetchOpenDesignUsageOptions extends QuotaFetchOptions {
    /** Override the dashboard cookie for tests or callers. */
    authCookie?: string;
    /** Override the workspace id for tests or callers. */
    workspaceId?: string;
    now?: () => number;
}
export declare function resolveOpenDesignCookie(options?: FetchOpenDesignUsageOptions): string | undefined;
export declare function resolveOpenDesignWorkspaceId(options?: FetchOpenDesignUsageOptions): string | undefined;
/** Convert a workspace billing snapshot to normalized quota windows. Pure. */
export declare function parseOpenDesignDashboard(raw: unknown, fetchedAt?: number): QuotaSnapshot;
/** Fetch OpenDesign dashboard quota. Never throws. */
export declare function fetchOpenDesignUsage(options?: FetchOpenDesignUsageOptions): Promise<QuotaSnapshot>;
