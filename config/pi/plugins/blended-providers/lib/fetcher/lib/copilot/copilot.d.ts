import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
/** `ai_credits`: token-based billing (AI Credits); `premium_requests`: legacy request billing. */
export type CopilotUnit = "ai_credits" | "premium_requests";
interface CopilotSnapshot {
    entitlement?: unknown;
    remaining?: unknown;
    quota_remaining?: unknown;
    percent_remaining?: unknown;
    credits_used?: unknown;
    unlimited?: unknown;
    token_based_billing?: unknown;
}
export interface CopilotInternalUser {
    copilot_plan?: unknown;
    quota_reset_date_utc?: unknown;
    quota_reset_date?: unknown;
    token_based_billing?: unknown;
    quota_snapshots?: {
        premium_interactions?: CopilotSnapshot | null;
        chat?: CopilotSnapshot | null;
    } | null;
}
/**
 * Windows of a `copilot_internal/user` reply. Pure.
 *
 * Two billing models report through the same snapshot: legacy premium requests
 * and token-based AI Credits. A token-based account reports negative remaining
 * once usage goes over the entitlement, next to a provider-clamped percentage —
 * so the reported percentage wins when it is valid, and a percentage that is
 * present but invalid is dropped rather than replaced by a derived one.
 */
export declare function parseCopilotUsage(input: unknown): QuotaWindow[];
export declare function fetchCopilotUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
export {};
