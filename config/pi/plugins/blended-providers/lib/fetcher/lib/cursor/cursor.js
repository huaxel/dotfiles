import { clampPercent, formatResetTime, safeError } from "../shared/format.js";
import { resolveCursorCookieHeader } from "./cursor-auth.js";
function parseIsoDate(value) {
    if (!value)
        return undefined;
    const date = new Date(value);
    return Number.isFinite(date.getTime()) ? date : undefined;
}
/** Cursor percent fields are already percentage units (0.36 = 0.36%). */
function cursorPercent(value) {
    if (value === undefined || !Number.isFinite(value))
        return undefined;
    return clampPercent(value);
}
const CURSOR_LABELS = {
    footer: { plan: "Plan", auto: "Auto", api: "API" },
    agentq: { plan: "total", auto: "auto-composer", api: "api-models" },
};
export function parseCursorUsageSummary(summary, labelStyle = "footer") {
    const labels = CURSOR_LABELS[labelStyle];
    const billingEnd = parseIsoDate(summary.billingCycleEnd);
    const resetsIn = billingEnd ? formatResetTime(billingEnd) : undefined;
    const resetsAt = billingEnd ? billingEnd.toISOString() : null;
    const resetDescription = billingEnd
        ? billingEnd.toLocaleString("en-US", {
            month: "short",
            day: "numeric",
            hour: "2-digit",
            minute: "2-digit",
        })
        : null;
    const plan = summary.individualUsage?.plan;
    const autoPercent = cursorPercent(plan?.autoPercentUsed);
    const apiPercent = cursorPercent(plan?.apiPercentUsed);
    const planUsedRaw = Number(plan?.used ?? 0);
    const planLimitRaw = Number(plan?.limit ?? 0);
    const overallUsed = summary.individualUsage?.overall?.used;
    const overallLimit = summary.individualUsage?.overall?.limit;
    const pooledUsed = summary.teamUsage?.pooled?.used;
    const pooledLimit = summary.teamUsage?.pooled?.limit;
    // Absence is not zero: omit the plan window when no percent or ratio can be
    // derived, rather than reporting a full quota at 0% used.
    let planPercent;
    if (plan?.totalPercentUsed !== undefined) {
        planPercent = cursorPercent(plan.totalPercentUsed);
    }
    else if (autoPercent !== undefined && apiPercent !== undefined) {
        planPercent = clampPercent((autoPercent + apiPercent) / 2);
    }
    else if (apiPercent !== undefined) {
        planPercent = apiPercent;
    }
    else if (autoPercent !== undefined) {
        planPercent = autoPercent;
    }
    else if (planLimitRaw > 0) {
        planPercent = clampPercent((planUsedRaw / planLimitRaw) * 100);
    }
    else if (overallLimit && overallLimit > 0 && overallUsed !== undefined) {
        planPercent = clampPercent((overallUsed / overallLimit) * 100);
    }
    else if (pooledLimit && pooledLimit > 0 && pooledUsed !== undefined) {
        planPercent = clampPercent((pooledUsed / pooledLimit) * 100);
    }
    const cycle = { windowMinutes: 30 * 24 * 60, kind: "monthly" };
    const windows = [];
    if (planPercent !== undefined) {
        windows.push({
            slot: "primary",
            label: labels.plan,
            usedPercent: planPercent,
            ...cycle,
            resetsIn,
            resetsAt,
            resetDescription,
        });
    }
    if (autoPercent !== undefined) {
        windows.push({
            slot: "secondary",
            label: labels.auto,
            usedPercent: autoPercent,
            ...cycle,
            resetsIn,
            resetsAt,
            resetDescription,
        });
    }
    if (apiPercent !== undefined) {
        windows.push({
            slot: "tertiary",
            label: labels.api,
            usedPercent: apiPercent,
            ...cycle,
            resetsIn,
            resetsAt,
            resetDescription,
        });
    }
    const onDemand = summary.individualUsage?.onDemand;
    if (onDemand?.enabled) {
        windows.push({
            label: "on-demand",
            usedPercent: onDemand.used != null && onDemand.limit
                ? clampPercent((onDemand.used / onDemand.limit) * 100)
                : 0,
            ...cycle,
            resetsIn,
            resetsAt,
            resetDescription: onDemand.remaining != null
                ? `$${onDemand.remaining} remaining`
                : resetDescription,
        });
    }
    return windows;
}
async function fetchJsonWithCookie(url, cookieHeader, options = {}) {
    const { timeoutMs = 10_000, fetchImpl = fetch } = options;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetchImpl(url, {
            headers: {
                Accept: "application/json",
                Cookie: cookieHeader,
                "User-Agent": "pi-provider-usage",
            },
            redirect: "error",
            signal: controller.signal,
        });
        if (response.status === 401 || response.status === 403) {
            throw new Error("HTTP 401");
        }
        if (!response.ok)
            throw new Error(`HTTP ${response.status}`);
        return await response.json();
    }
    finally {
        clearTimeout(timer);
    }
}
export async function fetchCursorUsage(options = {}) {
    const cookieHeader = await resolveCursorCookieHeader();
    if (!cookieHeader) {
        return { provider: "Cursor", windows: [], error: "no-auth", fetchedAt: Date.now() };
    }
    try {
        const data = await fetchJsonWithCookie("https://cursor.com/api/usage-summary", cookieHeader, options);
        const windows = parseCursorUsageSummary(data, options.labelStyle);
        return { provider: "Cursor", windows, fetchedAt: Date.now() };
    }
    catch (error) {
        return { provider: "Cursor", windows: [], error: safeError(error), fetchedAt: Date.now() };
    }
}
