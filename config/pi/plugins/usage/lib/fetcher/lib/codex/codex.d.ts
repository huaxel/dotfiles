import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchCodexUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
