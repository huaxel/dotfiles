import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
/** Parse a Synthetic quota response, preserving provider labels and known slots. */
export declare function parseSyntheticUsage(input: unknown): QuotaWindow[];
export declare function fetchSyntheticUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
