import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchCopilotUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
