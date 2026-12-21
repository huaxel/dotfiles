import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare function fetchClaudeUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
