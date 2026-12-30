import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { authProviderBlock, loadAuthJson, resolveAuthValue } from "../auth/auth.js";
import { codexBarProviderCookie, envCookie } from "../auth/codexbar-config.js";
import { quotaSessionCookie } from "../auth/web-sessions.js";
function cursorDbPath() {
    const xdg = process.env.XDG_CONFIG_HOME?.trim();
    const base = xdg && xdg.startsWith("/") ? xdg : join(homedir(), ".config");
    return join(base, "Cursor", "User", "globalStorage", "state.vscdb");
}
function readSqliteValue(dbPath, key) {
    if (!existsSync(dbPath))
        return Promise.resolve(undefined);
    return new Promise((resolve) => {
        execFile("sqlite3", [dbPath, `SELECT value FROM ItemTable WHERE key = '${key.replace(/'/g, "''")}' LIMIT 1;`], { encoding: "utf-8", timeout: 2000 }, (error, stdout) => {
            if (error) {
                resolve(undefined);
                return;
            }
            const value = stdout.trim();
            resolve(value || undefined);
        });
    });
}
function jwtPayload(accessToken) {
    const parts = accessToken.split(".");
    if (parts.length < 2)
        return undefined;
    let payload = parts[1].replace(/-/g, "+").replace(/_/g, "/");
    payload += "=".repeat((4 - (payload.length % 4)) % 4);
    try {
        return JSON.parse(Buffer.from(payload, "base64").toString("utf-8"));
    }
    catch {
        return undefined;
    }
}
function cursorUserIdFromToken(accessToken) {
    const json = jwtPayload(accessToken);
    const sub = typeof json?.sub === "string" ? json.sub : "";
    const userId = sub.split("|").filter(Boolean).pop();
    if (!userId || !/^[A-Za-z0-9._-]+$/.test(userId))
        return undefined;
    return userId;
}
function tokenExpiresAt(accessToken) {
    const json = jwtPayload(accessToken);
    const exp = json?.exp;
    return typeof exp === "number" && Number.isFinite(exp) ? exp : undefined;
}
export function cursorCookieFromAccessToken(accessToken) {
    const trimmed = accessToken.trim();
    if (!trimmed)
        return undefined;
    const exp = tokenExpiresAt(trimmed);
    if (exp !== undefined && exp * 1000 <= Date.now() + 60_000)
        return undefined;
    const userId = cursorUserIdFromToken(trimmed);
    if (!userId)
        return undefined;
    return `WorkosCursorSessionToken=${userId}%3A%3A${trimmed}`;
}
export async function resolveCursorCookieHeader() {
    const session = quotaSessionCookie("cursor");
    if (session)
        return session;
    const env = envCookie("CURSOR_COOKIE");
    if (env)
        return env;
    const auth = loadAuthJson();
    const entry = authProviderBlock(auth, "cursor");
    if (entry) {
        const cookie = resolveAuthValue(entry.cookie);
        if (cookie)
            return cookie.trim();
    }
    const codexBar = codexBarProviderCookie("cursor");
    if (codexBar)
        return codexBar;
    const accessToken = await readSqliteValue(cursorDbPath(), "cursorAuth/accessToken");
    if (accessToken)
        return cursorCookieFromAccessToken(accessToken);
    return undefined;
}
