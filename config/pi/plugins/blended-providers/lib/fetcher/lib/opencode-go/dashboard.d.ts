import type { OpenCodeGoDashboardUsage } from "./types.ts";
/** Parse OpenCode Go workspace dashboard HTML for usage windows. */
export declare function parseOpenCodeGoDashboard(html: string): OpenCodeGoDashboardUsage;
export declare function isAuthenticatedWorkspaceUrl(url: string, workspaceId: string): boolean;
