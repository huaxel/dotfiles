import type { CursorLabelStyle, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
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
export interface FetchCursorUsageOptions {
    labelStyle?: CursorLabelStyle;
}
export declare function fetchCursorUsage(options?: FetchCursorUsageOptions): Promise<QuotaSnapshot>;
export {};
