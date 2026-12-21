import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchGeminiUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
