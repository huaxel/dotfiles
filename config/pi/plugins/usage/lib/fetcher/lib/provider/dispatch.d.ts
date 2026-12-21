import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare const PROVIDER_MAP: Record<string, string>;
export declare function detectProvider(providerId: string): string | null;
export type ProviderFetcher = (options?: QuotaFetchOptions) => Promise<QuotaSnapshot>;
export declare const PROVIDER_FETCHERS: Record<string, ProviderFetcher>;
export declare function fetchProviderUsage(providerIdOrAlias: string, options?: QuotaFetchOptions): Promise<QuotaSnapshot | null>;
/** Fetch several providers concurrently; unknown providers are omitted and failures remain isolated. */
export declare function fetchAllProviderUsage(providerIds: string[], options?: QuotaFetchOptions): Promise<QuotaSnapshot[]>;
export declare const fetchQuota: typeof fetchProviderUsage;
