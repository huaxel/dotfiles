import type { QuotaCredits, QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
export declare const VERCEL_GATEWAY_CREDITS_URL = "https://ai-gateway.vercel.sh/v1/credits";
/** Parse GET /v1/credits into footer windows and an optional credit balance. */
export declare function parseVercelCredits(raw: unknown): {
    windows: QuotaWindow[];
    credits?: QuotaCredits;
};
/** Resolve the credential Pi already has for the gateway. */
export declare function resolveVercelGatewayKey(options?: QuotaFetchOptions): string | undefined;
/** Fetch Vercel AI Gateway credits. Never throws. */
export declare function fetchVercelGatewayUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
