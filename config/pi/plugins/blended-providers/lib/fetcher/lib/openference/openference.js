import { clampPercent, safeError } from "../shared/format.js";
import { authCredential, resolveAuthValue } from "../auth/auth.js";
export const OPENFERENCE_USAGE_URL = "https://openference.com/api/user/me";
const MAX_RESPONSE_BYTES = 64 * 1024;
const DEFAULT_WINDOW_HOURS = 5;
function asObject(value) {
    return value && typeof value === "object" && !Array.isArray(value)
        ? value
        : undefined;
}
function finiteNumber(value) {
    if (typeof value !== "number" && typeof value !== "string")
        return undefined;
    if (typeof value === "string" && !value.trim())
        return undefined;
    const n = Number(value);
    return Number.isFinite(n) ? n : undefined;
}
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
function resetInFromEpochMs(ms, now) {
    const value = finiteNumber(ms);
    if (value === undefined)
        return undefined;
    // Openference reports resets as epoch milliseconds.
    const milliseconds = value > 10_000_000_000 ? value : value * 1000;
    return formatResetIn(Math.max(0, Math.ceil((milliseconds - now) / 1000)));
}
/**
 * Pick the "used" value for a window, mirroring the dashboard `tst()` helper:
 * prefer `usage.<quotaKey>`, then `limits.<quotaKey>`, then `limits.<requestsKey>`
 * (a cost-weighted quota is always preferred over a raw request count).
 */
function pickUsed(usage, limits, quotaKey, requestsKey) {
    return (finiteNumber(usage?.[quotaKey]) ??
        finiteNumber(limits?.[quotaKey]) ??
        finiteNumber(limits?.[requestsKey]));
}
function pickLimit(plan, key) {
    const value = finiteNumber(plan?.[key]);
    return value !== undefined && value > 0 ? value : undefined;
}
function buildWindow(used, limit, reset, label) {
    if (used === undefined || limit === undefined || limit <= 0)
        return null;
    return {
        label,
        usedPercent: clampPercent((used / limit) * 100),
        resetsIn: reset,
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
    const windowHours = finiteNumber(plan?.windowHours) ?? DEFAULT_WINDOW_HOURS;
    const window = buildWindow(pickUsed(usage, limits, "windowQuotaUsed", "windowRequests"), pickLimit(plan, "requestsPerWindow"), resetInFromEpochMs(limits?.windowResetAt, now), `${windowHours}h`);
    if (window)
        windows.push(window);
    const week = buildWindow(pickUsed(usage, limits, "weekQuotaUsed", "weekRequests"), pickLimit(plan, "requestsPerWeek"), resetInFromEpochMs(limits?.weeklyResetAt, now), "Week");
    if (week)
        windows.push(week);
    return windows;
}
async function readTextLimited(response) {
    const contentLength = Number(response.headers.get("content-length"));
    if (Number.isFinite(contentLength) && contentLength > MAX_RESPONSE_BYTES) {
        throw new Error("response-too-large");
    }
    const reader = response.body?.getReader();
    if (!reader)
        return "";
    const chunks = [];
    let total = 0;
    try {
        while (true) {
            const { done, value } = await reader.read();
            if (done)
                break;
            total += value.byteLength;
            if (total > MAX_RESPONSE_BYTES) {
                await reader.cancel();
                throw new Error("response-too-large");
            }
            chunks.push(value);
        }
    }
    finally {
        reader.releaseLock();
    }
    const bytes = new Uint8Array(total);
    let offset = 0;
    for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.byteLength;
    }
    return new TextDecoder().decode(bytes);
}
async function responseJson(response) {
    return JSON.parse(await readTextLimited(response));
}
function quotaExceededWindows(raw, now) {
    const body = asObject(raw);
    if (!body)
        return [];
    const resetAt = typeof body.resets_at === "string" ? body.resets_at : undefined;
    const resetMs = resetAt ? Date.parse(resetAt) : NaN;
    const resetsIn = Number.isFinite(resetMs)
        ? formatResetIn(Math.max(0, Math.ceil((resetMs - now) / 1000)))
        : undefined;
    const window = { label: "5h", usedPercent: 100, resetsIn };
    if (body.code === "weekly_request_limit_exceeded")
        window.label = "Week";
    return [window];
}
/** Fetch Openference's authenticated usage endpoint. Never throws. */
export async function fetchOpenferenceUsage(apiKey, options = {}) {
    const key = apiKey || resolveAuthValue(process.env.OPENFERENCE_API_KEY) || authCredential("openference");
    if (!key)
        return { provider: "Openference", windows: [], error: "no-auth", fetchedAt: Date.now() };
    const { timeoutMs = 10_000, fetchImpl = fetch, now = Date.now } = options;
    const fetchedAt = Date.now();
    try {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), timeoutMs);
        let response;
        try {
            response = await fetchImpl(OPENFERENCE_USAGE_URL, {
                headers: {
                    Authorization: `Bearer ${key}`,
                    Accept: "application/json",
                    "User-Agent": "pi/openference",
                },
                redirect: "error",
                signal: controller.signal,
            });
        }
        finally {
            clearTimeout(timer);
        }
        if (response.status === 401 || response.status === 403) {
            return { provider: "Openference", windows: [], error: "auth-expired", fetchedAt };
        }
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
}
