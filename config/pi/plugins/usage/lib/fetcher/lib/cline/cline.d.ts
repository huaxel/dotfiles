import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export interface ClineUsageItem {
    createdAt?: string;
    costUsd?: number;
}
export declare function clineApiKey(explicit?: string): string | undefined;
export declare function fetchClineUsage(apiKeyOrOptions?: string | QuotaFetchOptions, maybeOptions?: QuotaFetchOptions): Promise<QuotaSnapshot>;
