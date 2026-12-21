import { authCredential, authProviderBlock, loadAuthJson, resolveAuthValue } from "../auth/auth.js";
import { clampPercent, formatResetSeconds } from "../shared/format.js";
import { fetchDashboardUsage } from "./fetch.js";
import { fetchUsageApi } from "./usage-api.js";
export function buildOpencodeGoWindows(parsed) {
    const windows = [];
    if (parsed.rolling) {
        windows.push({
            label: "5h",
            usedPercent: clampPercent(parsed.rolling.usagePercent),
            resetsIn: formatResetSeconds(parsed.rolling.resetInSec),
        });
    }
    if (parsed.weekly) {
        windows.push({
            label: "Week",
            usedPercent: clampPercent(parsed.weekly.usagePercent),
            resetsIn: formatResetSeconds(parsed.weekly.resetInSec),
        });
    }
    if (parsed.monthly) {
        windows.push({
            label: "Month",
            usedPercent: clampPercent(parsed.monthly.usagePercent),
            resetsIn: formatResetSeconds(parsed.monthly.resetInSec),
        });
    }
    return windows;
}
export async function fetchOpencodeGoUsage(options = {}) {
    const auth = loadAuthJson();
    const key = options.apiKey ||
        resolveAuthValue(process.env.OPENCODE_API_KEY) ||
        authCredential("opencode-go", "opencode");
    if (key) {
        const usage = await fetchUsageApi(key, {
            timeoutMs: options.timeoutMs,
            fetchImpl: options.fetchImpl,
        });
        if (usage.rolling || usage.weekly || usage.monthly) {
            return {
                provider: "opencode-go",
                windows: buildOpencodeGoWindows(usage),
                fetchedAt: Date.now(),
            };
        }
    }
    // Fall back to single-account quota-status config.
    const quotaCfg = authProviderBlock(auth, "quota-status")?.["opencode-go"];
    const workspaceId = (options.workspaceId || resolveAuthValue(quotaCfg?.workspaceId) || "").trim();
    const authCookie = (options.authCookie || resolveAuthValue(quotaCfg?.authCookie) || "").trim();
    if (!workspaceId || !authCookie) {
        return { provider: "opencode-go", windows: [], error: "no-auth", fetchedAt: Date.now() };
    }
    const parsed = await fetchDashboardUsage(workspaceId, authCookie);
    if (!parsed || (!parsed.rolling && !parsed.weekly && !parsed.monthly)) {
        return { provider: "opencode-go", windows: [], error: parsed?.error || "no-auth", fetchedAt: Date.now() };
    }
    if (parsed.error) {
        return { provider: "opencode-go", windows: [], error: parsed.error, fetchedAt: Date.now() };
    }
    return { provider: "opencode-go", windows: buildOpencodeGoWindows(parsed), fetchedAt: Date.now() };
}
