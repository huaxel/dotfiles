import type { CursorLabelStyle, QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
interface CursorUsageSummary {
    billingCycleEnd?: string;
    individualUsage?: {
        plan?: {
            used?: number;
            limit?: number;
            autoPercentUsed?: number;
            apiPercentUsed?: number;
            totalPercentUsed?: number;
        };
        onDemand?: {
            enabled?: boolean;
            used?: number;
            limit?: number;
            remaining?: number;
        };
        overall?: {
            used?: number;
            limit?: number;
        };
    };
    teamUsage?: {
        pooled?: {
            used?: number;
            limit?: number;
        };
    };
    membershipType?: string;
    isUnlimited?: boolean;
    billingCycleStart?: string;
}
export declare function parseCursorUsageSummary(summary: CursorUsageSummary, labelStyle?: CursorLabelStyle): QuotaWindow[];
export interface FetchCursorUsageOptions extends QuotaFetchOptions {
    /**
     * @deprecated Display labels belong to the consumer. Windows always carry a
     * stable `slot` (`primary`/`secondary`/`tertiary`) so callers can map their
     * own labels instead of selecting a UI vocabulary here.
     */
    labelStyle?: CursorLabelStyle;
}
export declare function fetchCursorUsage(options?: FetchCursorUsageOptions): Promise<QuotaSnapshot>;
export {};
