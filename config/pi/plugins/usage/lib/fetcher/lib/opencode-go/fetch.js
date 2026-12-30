// Shared dashboard fetch for OpenCode Go workspaces.
//
// Both pi-multi-opencode-go (failover extension) and pi-dynamic-footer used
// to duplicate this fetch + auth-URL check + parse chain. This module is the
// single source of truth; consumers wrap it with their own shapes.
import { isAuthenticatedWorkspaceUrl, parseOpenCodeGoDashboard } from "./dashboard.js";
import { readTextLimited } from "../shared/http.js";
import { safeError } from "../shared/format.js";
export const DEFAULT_USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Gecko/20100101 Firefox/148.0";
/**
 * Fetch and parse usage for one OpenCode Go workspace.
 * Never throws — failures become `{ error }` results.
 */
export async function fetchDashboardUsage(workspaceId, authCookie, options = {}) {
    const { timeoutMs = 10_000, userAgent = DEFAULT_USER_AGENT, fetchImpl = fetch, } = options;
    const url = `https://opencode.ai/workspace/${encodeURIComponent(workspaceId)}/go`;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetchImpl(url, {
            headers: {
                Cookie: `auth=${authCookie}`,
                "User-Agent": userAgent,
            },
            // The request carries a session cookie; never forward it across a redirect.
            redirect: "manual",
            signal: controller.signal,
        });
        if (response.status >= 300 && response.status < 400) {
            return { rolling: null, weekly: null, monthly: null, error: "auth-expired" };
        }
        if (!response.ok)
            throw new Error(`HTTP ${response.status}`);
        if (!isAuthenticatedWorkspaceUrl(response.url, workspaceId)) {
            return { rolling: null, weekly: null, monthly: null, error: "auth-expired" };
        }
        // Keep the abort timer active through the body read and cap its size.
        return parseOpenCodeGoDashboard(await readTextLimited(response));
    }
    catch (error) {
        const code = controller.signal.aborted ? "timeout" : safeError(error);
        return { rolling: null, weekly: null, monthly: null, error: code };
    }
    finally {
        clearTimeout(timer);
    }
}
