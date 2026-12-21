import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
/** Parse z.ai/BigModel limits into quota windows. Unsupported limit types are ignored. */
export declare function parseZaiUsage(input: unknown): QuotaWindow[];
export declare function fetchZaiUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
