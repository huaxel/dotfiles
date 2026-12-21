import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
import type { OpenCodeGoWindow } from "./types.ts";
export declare function buildOpencodeGoWindows(parsed: {
    rolling: OpenCodeGoWindow | null;
    weekly: OpenCodeGoWindow | null;
    monthly: OpenCodeGoWindow | null;
}): QuotaWindow[];
export declare function fetchOpencodeGoUsage(options?: QuotaFetchOptions & {
    workspaceId?: string;
    authCookie?: string;
}): Promise<QuotaSnapshot>;
