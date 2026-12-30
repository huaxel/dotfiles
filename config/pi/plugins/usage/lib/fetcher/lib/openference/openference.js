import { clampPercent, safeError } from "../shared/format.js";
import { readTextLimited } from "../shared/http.js";
import { asObject, numericValue } from "../shared/parse.js";
import { kindForWindowMinutes } from "../shared/windows.js";
import { authCredential, resolveAuthValue } from "../auth/auth.js";
export const OPENFERENCE_USAGE_URL = "https://openference.com/api/user/me";
const MAX_RESPONSE_BYTES = 64 * 1024;
const DEFAULT_WINDOW_HOURS = 5;
function formatResetIn(seconds) {
    if (seconds <= 0)
        return "now";
    const minutes = Math.floor(seconds / 60);
    if (minutes < 60)
        return `${minutes}m`;
    const hours = Math.floor(minutes / 60);
    const remainingMinutes = minutes % 60;
    if (hours < 24)
        return remainingMinutes ? `${hours}h${remainingMinutes}m` : `${hours}h`;
    const days = Math.floor(hours / 24);
    const remainingHours = hours % 24;
    return remainingHours ? `${days}d${remainingHours}h` : `${days}d`;
}
function resetDateFromEpochMs(ms) {
    const value = numericValue(ms);
    if (value === undefined)
        return undefined;
    // Openference reports resets as epoch milliseconds.
    const milliseconds = value > 10_000_000_000 ? value : value * 1000;
    const date = new Date(milliseconds);
    return Number.isFinite(date.getTime()) ? date : undefined;
}
function resetInFromDate(date, now) {
    if (!date)
        return undefined;
    return formatResetIn(Math.max(0, Math.ceil((date.getTime() - now) / 1000)));
}
/**
 * Pick the "used" value for a window, mirroring the dashboard `tst()` helper:
 * prefer `usage.<quotaKey>`, then `limits.<quotaKey>`, then `limits.<requestsKey>`
 * (a cost-weighted quota is always preferred over a raw request count).
 */
function pickUsed(usage, limits, quotaKey, requestsKey) {
    return (numericValue(usage?.[quotaKey]) ??
        numericValue(limits?.[quotaKey]) ??
        numericValue(limits?.[requestsKey]));
}
function pickLimit(plan, key) {
    const value = numericValue(plan?.[key]);
    return value !== undefined && value > 0 ? value : undefined;
}
function buildWindow(used, limit, resetDate, now, label, windowMinutes) {
    if (used === undefined || limit === undefined || limit <= 0)
        return null;
    const kind = kindForWindowMinutes(windowMinutes);
    return {
        label,
        usedPercent: clampPercent((used / limit) * 100),
        windowMinutes,
        ...(kind ? { kind } : {}),
        resetsIn: resetInFromDate(resetDate, now),
        ...(resetDate ? { resetsAt: resetDate.toISOString() } : {}),
    };
}
/** Parse a successful `GET /api/user/me` response into footer windows. */
export function parseOpenferenceUsage(raw, now = Date.now()) {
    const object = asObject(raw);
    if (!object)
        return [];
    const usage = asObject(object.usage);
    const plan = asObject(object.plan);
    const limits = asObject(object.limits);
    const windows = [];
    const windowHours = numericValue(plan?.windowHours) ?? DEFAULT_WINDOW_HOURS;
    const window = buildWindow(pickUsed(usage, limits, "windowQuotaUsed", "windowRequests"), pickLimit(plan, "requestsPerWindow"), resetDateFromEpochMs(limits?.windowResetAt), now, `${windowHours}h`, windowHours * 60);
    if (window)
        windows.push(window);
    const week = buildWindow(pickUsed(usage, limits, "weekQuotaUsed", "weekRequests"), pickLimit(plan, "requestsPerWeek"), resetDateFromEpochMs(limits?.weeklyResetAt), now, "Week", 7 * 24 * 60);
    if (week)
        windows.push(week);
    return windows;
}
async function responseJson(response) {
    return JSON.parse(await readTextLimited(response, MAX_RESPONSE_BYTES));
}
function quotaExceededWindows(raw, now) {
    const body = asObject(raw);
    if (!body)
        return [];
    const resetAt = typeof body.resets_at === "string" ? body.resets_at : undefined;
    const resetMs = resetAt ? Date.parse(resetAt) : NaN;
    const resetDate = Number.isFinite(resetMs) ? new Date(resetMs) : undefined;
    const resetsIn = resetInFromDate(resetDate, now);
    const weekly = body.code === "weekly_request_limit_exceeded";
    const windowMinutes = weekly ? 7 * 24 * 60 : 5 * 60;
    const window = {
        label: weekly ? "Week" : "5h",
        usedPercent: 100,
        windowMinutes,
        kind: weekly ? "weekly" : "session",
        resetsIn,
        ...(resetDate ? { resetsAt: resetDate.toISOString() } : {}),
    };
    return [window];
}
/** Fetch Openference's authenticated usage endpoint. Never throws. */
export async function fetchOpenferenceUsage(apiKey, options = {}) {
    const key = apiKey || resolveAuthValue(process.env.OPENFERENCE_API_KEY) || authCredential("openference");
    if (!key)
        return { provider: "Openference", windows: [], error: "no-auth", fetchedAt: Date.now() };
    const { timeoutMs = 10_000, fetchImpl = fetch, now = Date.now } = options;
    const fetchedAt = Date.now();
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetchImpl(OPENFERENCE_USAGE_URL, {
            headers: {
                Authorization: `Bearer ${key}`,
                Accept: "application/json",
                "User-Agent": "pi/openference",
            },
            redirect: "error",
            signal: controller.signal,
        });
        if (response.status === 401 || response.status === 403) {
            return { provider: "Openference", windows: [], error: "auth-expired", fetchedAt };
        }
        // Keep the abort timer active through the body read.
        const body = await responseJson(response);
        if (response.status === 402) {
            const windows = quotaExceededWindows(body, now());
            if (windows.length > 0)
                return { provider: "Openference", windows, fetchedAt };
        }
        if (!response.ok)
            throw new Error(`HTTP ${response.status}`);
        const windows = parseOpenferenceUsage(body, now());
        return {
            provider: "Openference",
            windows,
            ...(windows.length === 0 ? { error: "invalid-response" } : {}),
            fetchedAt,
        };
    }
    catch (error) {
        return { provider: "Openference", windows: [], error: safeError(error), fetchedAt };
    }
    finally {
        clearTimeout(timer);
    }
}
