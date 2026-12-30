import type { QuotaWindow } from "../shared/quota-types.ts";
/** Plain header objects and `Headers` instances are both accepted. */
export type HeaderSource = Record<string, string | undefined> | {
    get(name: string): string | null;
};
/**
 * Parse the unified rate-limit headers into quota windows. Returns `[]` when
 * none are present (API-key account, or a transport that drops them).
 */
export declare function parseClaudeRateLimitHeaders(source: HeaderSource): QuotaWindow[];
