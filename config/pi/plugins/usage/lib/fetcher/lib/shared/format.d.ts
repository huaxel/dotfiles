export declare function clampPercent(value: number): number;
export declare function normalizePercent(value: number): number;
export declare function formatResetTime(date: Date): string;
export declare function formatResetSeconds(seconds: number | undefined): string | undefined;
import type { QuotaErrorCode } from "./quota-types.ts";
export declare function safeError(error: unknown): QuotaErrorCode;
