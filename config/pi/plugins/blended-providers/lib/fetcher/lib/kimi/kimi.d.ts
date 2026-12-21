import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchKimiUsage(apiKeyOrOptions?: string | QuotaFetchOptions, maybeOptions?: QuotaFetchOptions): Promise<QuotaSnapshot>;
