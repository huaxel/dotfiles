import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow, QuotaWindowKind } from "../shared/quota-types.ts";
export declare const ROUTERPLUS_PROVIDER = "routerplus";
export declare const ROUTERPLUS_DEFAULT_BASE_URL = "https://api.routerplus.com/v1";
export declare const ROUTERPLUS_CONSOLE_PASS_URL = "https://app.routerplus.com/console/pass";
export declare const ROUTERPLUS_ACTIVITY_URL = "https://api.routerplus.com/v1/activity";
export declare const ROUTERPLUS_PASS_MODEL = "deepseek/deepseek-v4.1-flash-1214";
export declare const ROUTERPLUS_PASS_PRICES: {
    readonly input: 0.3;
    readonly cachedInput: 0.006;
    readonly output: 1.2;
};
export type RouterPlusWindowKind = QuotaWindowKind;
export type RouterPlusQuotaWindow = QuotaWindow;
export type RouterPlusQuotaSnapshot = QuotaSnapshot;
export interface PassPlan {
    id: "pass" | "plus" | "max";
    name: string;
    allowanceUsd: number;
    rpm: number;
    tpm: number;
}
export declare const PASS_PLANS: readonly PassPlan[];
export interface RouterPlusHeaderState {
    remainingRpm?: number;
    remainingTpm?: number;
    observedAt: number;
}
export interface RouterPlusPassUsage {
    planName: string;
    usedUsd: number;
    allowanceUsd: number;
    renews?: string;
}
export interface RouterPlusPassConfig {
    renewalDay?: number;
    allowanceUsd?: number;
    planName?: string;
}
export interface RouterPlusUsageOptions extends QuotaFetchOptions {
    env?: NodeJS.ProcessEnv;
    now?: () => number;
    agentDir?: string;
    sessionFile?: string;
}
export interface ParseRouterPlusUsageOptions {
    env?: NodeJS.ProcessEnv;
    observed?: {
        maxRpm: number;
        maxTpm: number;
    };
    headers?: RouterPlusHeaderState;
    passPage?: RouterPlusPassUsage;
}
/** Record RouterPlus rate-limit headers from a provider response. */
export declare function recordRouterPlusHeaders(headers: Record<string, string> | undefined, now?: number): void;
/** Test support: forget headers observed in this process. */
export declare function resetRouterPlusUsageState(): void;
export declare function routerPlusHeaderState(): {
    last?: RouterPlusHeaderState;
    maxRpm: number;
    maxTpm: number;
};
/** The pass plan, from an explicit override or the highest remaining values seen. */
export declare function inferPassPlan(env?: NodeJS.ProcessEnv, observed?: {
    maxRpm: number;
    maxTpm: number;
}): PassPlan;
/** RouterPlus inference key from the environment or pi's auth store. */
export declare function resolveRouterPlusKey(env?: NodeJS.ProcessEnv, agentDir?: string): string | undefined;
/** RouterPlus console session cookie from env, a session file, or quota-sessions.json. */
export declare function resolveRouterPlusSessionCookie(env?: NodeJS.ProcessEnv, agentDir?: string, sessionFile?: string): string | undefined;
/** RouterPlus management key from env, a key file, or auth.json. */
export declare function resolveRouterPlusManagementKey(env?: NodeJS.ProcessEnv, agentDir?: string): string | undefined;
/** Pass period and allowance settings from ~/.config/routerplus/pass.json or env. */
export declare function resolveRouterPlusPassConfig(env?: NodeJS.ProcessEnv): RouterPlusPassConfig;
/** Start of the current monthly pass period, from the renewal day. */
export declare function passPeriodStart(nowMs: number, renewalDay?: number): Date;
/** Next renewal date after now, from the renewal day. */
export declare function nextRenewalDate(nowMs: number, renewalDay?: number): Date | undefined;
/** Parse the server-rendered /console/pass page into the exact pass usage. */
export declare function parseRouterPlusPassPage(html: string): RouterPlusPassUsage | undefined;
/** Turn GET /v1/usage into a normalized quota snapshot. Pure. */
export declare function parseRouterPlusUsage(raw: unknown, fetchedAt?: number, options?: ParseRouterPlusUsageOptions): QuotaSnapshot;
/** Compute the current pass usage from GET /v1/activity token totals. */
export declare function fetchRouterPlusActivityPassUsage(options?: RouterPlusUsageOptions): Promise<RouterPlusPassUsage | undefined>;
/** Fetch the exact monthly pass usage from the signed-in console page. */
export declare function fetchRouterPlusPassUsage(options?: RouterPlusUsageOptions): Promise<RouterPlusPassUsage | undefined>;
/** Fetch RouterPlus usage. Never throws. */
export declare function fetchRouterPlusUsage(options?: RouterPlusUsageOptions): Promise<QuotaSnapshot>;
