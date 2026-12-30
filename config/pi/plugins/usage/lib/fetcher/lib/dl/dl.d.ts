import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
export declare const DEFAULT_DL_BASE_URL = "https://api.dl.new";
interface DlCredential {
    key: string;
    baseUrl: string;
}
/** Accept an origin, an origin ending in /v1, or leave it undefined. */
export declare function normalizeDlBaseUrl(raw: string | undefined): string | undefined;
/** Where the `dl` CLI writes the key created by `dl login`. */
export declare function dlKeyFilePath(env?: NodeJS.ProcessEnv, home?: string): string;
/** Raw key from the caller, environment, or dl's sign-in file. */
export declare function resolveDlCredential(options?: QuotaFetchOptions): Promise<DlCredential | undefined>;
/** Turn dl's budget object into the one weekly window the footer can meter. */
export declare function parseDlUsage(raw: unknown, now?: number): QuotaWindow[];
/** Fetch dl's weekly subscription usage. Never throws. */
export declare function fetchDlUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
export {};
