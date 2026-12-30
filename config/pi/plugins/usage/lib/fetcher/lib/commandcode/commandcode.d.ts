import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
export declare function resolveCommandCodeCookieHeader(): string | undefined;
export declare function resolveCommandCodeBearerToken(explicit?: string): string | undefined;
export declare function parseCommandCodeCredits(data: any): {
    monthlyRemaining: number;
    fiveHour?: QuotaWindow;
    weekly?: QuotaWindow;
};
export declare function parseCommandCodeSubscription(data: any): {
    planId?: string;
    periodEnd?: Date;
};
export declare function buildCommandCodeWindows(credits: ReturnType<typeof parseCommandCodeCredits>, subscription: ReturnType<typeof parseCommandCodeSubscription>): QuotaWindow[];
export declare function fetchCommandCodeUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
