import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchUmansUsage(apiKeyOrOptions?: string | QuotaFetchOptions, maybeOptions?: QuotaFetchOptions): Promise<QuotaSnapshot>;
