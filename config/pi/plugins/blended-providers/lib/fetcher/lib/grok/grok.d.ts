import type { QuotaFetchOptions, QuotaSnapshot } from "../shared/quota-types.ts";
export declare const GROK_CREDITS_ENDPOINT = "https://cli-chat-proxy.grok.com/v1/billing?format=credits";
/** Parse the scope-keyed auth.json written by `grok login`, preferring SuperGrok OIDC. */
export declare function parseGrokAuthFile(contents: string): string | undefined;
export declare function fetchGrokUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
