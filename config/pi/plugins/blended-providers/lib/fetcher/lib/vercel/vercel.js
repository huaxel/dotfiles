// Vercel AI Gateway usage via its REST credits endpoint.
//
// Pi's provider id is `vercel-ai-gateway`; the credential lives in Pi's
// auth.json, AI_GATEWAY_API_KEY, or a Vercel OIDC token. GET /v1/credits
// reports the team's credit balance plus the Token Pass grant and its 5-hour
// window, which is the allowance that actually stops requests (HTTP 402).
import { authCredential, resolveAuthValue } from "../auth/auth.js";
import { clampPercent, formatResetTime, safeError } from "../shared/format.js";
import { readTextLimited } from "../shared/http.js";
import { asObject, numericValue, parseDateString } from "../shared/parse.js";
import { kindForWindowMinutes } from "../shared/windows.js";
export const VERCEL_GATEWAY_CREDITS_URL = "https://ai-gateway.vercel.sh/v1/credits";
const WINDOW_MINUTES = 5 * 60;
function resetFields(raw, windowMinutes) {
    const date = parseDateString(raw);
    if (!date)
        return {};
    return {
        ...(windowMinutes
            ? { windowMinutes, kind: kindForWindowMinutes(windowMinutes) ?? "other" }
            : { kind: "monthly" }),
        resetsAt: date.toISOString(),
        resetsIn: formatResetTime(date),
    };
}
function window(label, used, limit, rawReset, windowMinutes) {
    if (!(limit > 0) || !Number.isFinite(used))
        return null;
    return {
        label,
        usedPercent: clampPercent((used / limit) * 100),
        ...resetFields(rawReset, windowMinutes),
    };
}
/** Parse GET /v1/credits into footer windows and an optional credit balance. */
export function parseVercelCredits(raw) {
    const object = asObject(raw);
    if (!object)
        return { windows: [] };
    const windows = [];
    const pass = asObject(object.token_pass);
    if (pass) {
        const granted = numericValue(pass.granted);
        const remaining = numericValue(pass.remaining);
        if (granted !== undefined && remaining !== undefined) {
            const month = window("Pass", Math.max(0, granted - remaining), granted, pass.resets_at);
            if (month)
                windows.push(month);
        }
        const liveWindow = asObject(pass.window);
        if (liveWindow) {
            const limit = numericValue(liveWindow.limit);
            const used = numericValue(liveWindow.used);
            if (limit !== undefined && used !== undefined) {
                const fiveHour = window("5h", used, limit, liveWindow.resets_at, WINDOW_MINUTES);
                if (fiveHour)
                    windows.push(fiveHour);
            }
        }
    }
    const rawBalance = object.balance;
    const balanceText = typeof rawBalance === "string" && rawBalance.trim()
        ? rawBalance.trim()
        : typeof rawBalance === "number" && Number.isFinite(rawBalance)
            ? String(rawBalance)
            : undefined;
    const balance = numericValue(rawBalance);
    const credits = balanceText === undefined
        ? undefined
        : {
            balance: balanceText.startsWith("$") ? balanceText : `$${balanceText}`,
            hasCredits: (balance ?? 0) > 0,
        };
    return { windows, ...(credits ? { credits } : {}) };
}
/** Resolve the credential Pi already has for the gateway. */
export function resolveVercelGatewayKey(options = {}) {
    return (options.apiKey?.trim() ||
        resolveAuthValue(process.env.AI_GATEWAY_API_KEY) ||
        resolveAuthValue(process.env.VERCEL_OIDC_TOKEN) ||
        authCredential("vercel-ai-gateway"));
}
/** Fetch Vercel AI Gateway credits. Never throws. */
export async function fetchVercelGatewayUsage(options = {}) {
    const fetchedAt = Date.now();
    const key = resolveVercelGatewayKey(options);
    if (!key) {
        return { provider: "vercel-ai-gateway", windows: [], error: "no-auth", fetchedAt };
    }
    const { timeoutMs = 10_000, fetchImpl = fetch } = options;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetchImpl(VERCEL_GATEWAY_CREDITS_URL, {
            headers: {
                authorization: `Bearer ${key}`,
                "content-type": "application/json",
            },
            redirect: "error",
            signal: controller.signal,
        });
        if (response.status === 401 || response.status === 403) {
            return { provider: "vercel-ai-gateway", windows: [], error: "auth-expired", fetchedAt };
        }
        if (!response.ok)
            throw new Error(`HTTP ${response.status}`);
        // Keep the abort timer active through the body read and cap its size.
        const raw = JSON.parse(await readTextLimited(response));
        const { windows, credits } = parseVercelCredits(raw);
        return {
            provider: "vercel-ai-gateway",
            windows,
            ...(credits ? { credits } : {}),
            ...(windows.length === 0 && !credits ? { error: "invalid-response" } : {}),
            fetchedAt,
        };
    }
    catch (error) {
        return { provider: "vercel-ai-gateway", windows: [], error: safeError(error), fetchedAt };
    }
    finally {
        clearTimeout(timer);
    }
}
