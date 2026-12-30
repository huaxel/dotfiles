import { authCredential, authProviderBlock, loadAuthJson, resolveAuthValue } from "../auth/auth.js";
import { clampPercent, formatResetSeconds } from "../shared/format.js";
import { fetchDashboardUsage } from "./fetch.js";
import { fetchUsageApi } from "./usage-api.js";
function opencodeGoWindow(source, label, windowMinutes, kind) {
    const resetInSec = Number.isFinite(source.resetInSec) ? Math.max(0, source.resetInSec) : 0;
    return {
        label,
        usedPercent: clampPercent(source.usagePercent),
        windowMinutes,
        ...(kind ? { kind } : {}),
        resetsIn: formatResetSeconds(source.resetInSec),
        resetsAt: new Date(Date.now() + resetInSec * 1000).toISOString(),
    };
}
export function buildOpencodeGoWindows(parsed) {
    const windows = [];
    if (parsed.rolling) {
        windows.push(opencodeGoWindow(parsed.rolling, "5h", 5 * 60, "session"));
    }
    if (parsed.weekly) {
        windows.push(opencodeGoWindow(parsed.weekly, "Week", 7 * 24 * 60, "weekly"));
    }
    if (parsed.monthly) {
        windows.push(opencodeGoWindow(parsed.monthly, "Month", 30 * 24 * 60, "monthly"));
    }
    return windows;
}
export async function fetchOpencodeGoUsage(options = {}) {
    const auth = loadAuthJson();
    const key = options.apiKey ||
        resolveAuthValue(process.env.OPENCODE_API_KEY) ||
        resolveAuthValue(process.env.OPENCODE_GO_KEY) ||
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
        // A configured key that failed is not "no auth"; report its own error
        // instead of falling through to the legacy dashboard cookie path.
        return {
            provider: "opencode-go",
            windows: [],
            error: usage.error ?? "invalid-response",
            fetchedAt: Date.now(),
        };
    }
    // Fall back to single-account quota-status config.
    const quotaCfg = authProviderBlock(auth, "quota-status")?.["opencode-go"];
    const workspaceId = (options.workspaceId || resolveAuthValue(quotaCfg?.workspaceId) || "").trim();
    const authCookie = (options.authCookie || resolveAuthValue(quotaCfg?.authCookie) || "").trim();
    if (!workspaceId || !authCookie) {
        return { provider: "opencode-go", windows: [], error: "no-auth", fetchedAt: Date.now() };
    }
    const parsed = await fetchDashboardUsage(workspaceId, authCookie, {
        timeoutMs: options.timeoutMs,
        fetchImpl: options.fetchImpl,
    });
    if (!parsed || (!parsed.rolling && !parsed.weekly && !parsed.monthly)) {
        return { provider: "opencode-go", windows: [], error: parsed?.error || "no-auth", fetchedAt: Date.now() };
    }
    if (parsed.error) {
        return { provider: "opencode-go", windows: [], error: parsed.error, fetchedAt: Date.now() };
    }
    return { provider: "opencode-go", windows: buildOpencodeGoWindows(parsed), fetchedAt: Date.now() };
}
