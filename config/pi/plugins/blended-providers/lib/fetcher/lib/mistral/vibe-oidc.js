import { execFile } from "node:child_process";
import { existsSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { readTextLimited } from "../shared/http.js";
import { finiteNumber } from "../shared/parse.js";
import { readVibeKeyringSecret, vibeHomePath } from "./vibe-secrets.js";
/** Vibe's OIDC credential slot and env contract (see vibe/setup/auth). */
const OIDC_KEYRING_SERVICE = "ai.mistral.vibe.oidc";
const OIDC_TOKEN_KEY = "cli-oidc:v1:tokens";
const OIDC_TOKENS_FILE = "oidc_tokens.json";
const AUTH_MECHANISM_FILE = "auth_mechanism.json";
const OIDC_DEFAULT_ISSUER = "https://auth.mistral.ai";
const OIDC_REGISTRATIONS = {
    "https://auth.mistral.ai": {
        clientId: "829da7e7-628f-4795-829a-8cca609c76d4",
        audience: "https://api.mistral.ai",
    },
    "https://auth.globalaegis.net": {
        clientId: "3484b11e-2029-4a52-b289-dc826fc03c00",
        audience: "https://api.globalaegis.net",
    },
};
const OIDC_FRESH_LEEWAY_S = 30;
const OIDC_MAX_FILE_BYTES = 1_000_000;
const OIDC_WORKSPACE_PAGE_SIZE = 100;
const OIDC_WORKSPACE_MAX_PAGES = 10;
const OIDC_PYTHON_TIMEOUT_MS = 10_000;
const OIDC_TOKEN_MARKER = "VIBE_ID_TOKEN=";
const OIDC_RESOLVER_SCRIPT = [
    "import sys",
    "from vibe.setup.auth._oidc_runtime import _resolve_id_token_with_generation",
    "try:",
    "    token, _ = _resolve_id_token_with_generation()",
    "except Exception:",
    "    raise SystemExit(1)",
    "if not token:",
    "    raise SystemExit(1)",
    `sys.stdout.write(${JSON.stringify(OIDC_TOKEN_MARKER)} + token)`,
].join("\n");
function httpsUrl(value) {
    try {
        const url = new URL(value);
        if (url.protocol !== "https:" || url.username || url.password)
            return undefined;
        if (url.search || url.hash)
            return undefined;
        return value;
    }
    catch {
        return undefined;
    }
}
export function resolveVibeOidcConfig(env = process.env) {
    const issuer = env.VIBE_CLI_OIDC_ISSUER?.trim() || OIDC_DEFAULT_ISSUER;
    const registration = OIDC_REGISTRATIONS[issuer];
    const clientId = env.VIBE_CLI_OIDC_CLIENT_ID?.trim() || registration?.clientId || "";
    const audience = env.VIBE_CLI_OIDC_AUDIENCE?.trim() || registration?.audience || "";
    if (!httpsUrl(issuer) || !clientId || !httpsUrl(audience))
        return undefined;
    return { issuer, clientId, audience };
}
function nonEmptyString(value) {
    return typeof value === "string" && value.trim() ? value.trim() : undefined;
}
export function parseVibeOidcTokens(text) {
    let parsed;
    try {
        parsed = JSON.parse(text);
    }
    catch {
        return undefined;
    }
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed))
        return undefined;
    const raw = parsed;
    if (raw.version !== 1)
        return undefined;
    const issuer = nonEmptyString(raw.issuer);
    const clientId = nonEmptyString(raw.client_id);
    const audience = nonEmptyString(raw.audience);
    const subject = nonEmptyString(raw.subject);
    const accessToken = nonEmptyString(raw.access_token);
    const idToken = nonEmptyString(raw.id_token);
    const expiresAt = finiteNumber(raw.expires_at);
    if (!issuer ||
        !clientId ||
        !audience ||
        !subject ||
        !accessToken ||
        !idToken ||
        expiresAt === undefined) {
        return undefined;
    }
    let tenant;
    if (raw.tenant && typeof raw.tenant === "object" && !Array.isArray(raw.tenant)) {
        const record = raw.tenant;
        const organizationId = nonEmptyString(record.organization_id);
        if (organizationId) {
            tenant = {
                selection: typeof record.selection === "string" ? record.selection.trim() : "",
                organizationId,
                workspaceId: typeof record.workspace_id === "string" ? record.workspace_id.trim() : "",
            };
        }
    }
    const refreshToken = nonEmptyString(raw.refresh_token);
    const idTokenExpiresAt = finiteNumber(raw.id_token_expires_at);
    return {
        issuer,
        clientId,
        audience,
        subject,
        accessToken,
        ...(refreshToken ? { refreshToken } : {}),
        idToken,
        expiresAt,
        ...(idTokenExpiresAt !== undefined ? { idTokenExpiresAt } : {}),
        ...(tenant ? { tenant } : {}),
    };
}
function decodeStoredJson(raw) {
    if (raw.startsWith("{"))
        return raw;
    if (!/^(?:[0-9a-fA-F]{2})+$/.test(raw))
        return raw;
    try {
        const decoded = Buffer.from(raw, "hex").toString("utf-8");
        return decoded.startsWith("{") ? decoded : raw;
    }
    catch {
        return raw;
    }
}
function readOidcTokensFile() {
    try {
        const path = join(vibeHomePath(), OIDC_TOKENS_FILE);
        const stats = statSync(path);
        if (!stats.isFile() || stats.size > OIDC_MAX_FILE_BYTES)
            return undefined;
        const payload = JSON.parse(readFileSync(path, "utf-8"));
        if (!payload || typeof payload !== "object" || Array.isArray(payload))
            return undefined;
        const record = payload;
        if (record.version !== 1)
            return undefined;
        if (!record.entries || typeof record.entries !== "object" || Array.isArray(record.entries)) {
            return undefined;
        }
        const encoded = record.entries[OIDC_TOKEN_KEY];
        return typeof encoded === "string" ? parseVibeOidcTokens(encoded) : undefined;
    }
    catch {
        return undefined;
    }
}
async function readOidcTokensKeyring() {
    const raw = await readVibeKeyringSecret(OIDC_KEYRING_SERVICE, OIDC_TOKEN_KEY);
    return raw ? parseVibeOidcTokens(decodeStoredJson(raw)) : undefined;
}
async function readStoredOidcTokens() {
    const store = process.env.VIBE_TOKEN_STORE?.trim().toLowerCase() ?? "";
    if (store === "memory")
        return undefined;
    if (store === "file")
        return readOidcTokensFile();
    if (store === "keyring" || store === "") {
        const fromKeyring = await readOidcTokensKeyring();
        if (fromKeyring || store === "keyring")
            return fromKeyring;
        return readOidcTokensFile();
    }
    return undefined;
}
function readPersistedAuthMechanism() {
    try {
        const path = join(vibeHomePath(), AUTH_MECHANISM_FILE);
        const stats = statSync(path);
        if (!stats.isFile() || stats.size > 65_536)
            return undefined;
        const parsed = JSON.parse(readFileSync(path, "utf-8"));
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed))
            return undefined;
        const mechanism = parsed.mechanism;
        return typeof mechanism === "string" ? mechanism.trim().toLowerCase() : undefined;
    }
    catch {
        return undefined;
    }
}
function oidcEnabledInEnv() {
    const value = process.env.VIBE_CLI_OIDC_ENABLED?.trim().toLowerCase() ?? "";
    return value === "1" || value === "true";
}
function isFresh(tokens) {
    const now = Date.now() / 1000;
    return (tokens.expiresAt > now + OIDC_FRESH_LEEWAY_S &&
        tokens.idTokenExpiresAt !== undefined &&
        tokens.idTokenExpiresAt > now + OIDC_FRESH_LEEWAY_S);
}
function findOnPath(command) {
    const pathEnv = process.env.PATH ?? "";
    for (const directory of pathEnv.split(process.platform === "win32" ? ";" : ":")) {
        if (!directory)
            continue;
        const candidate = join(directory, command);
        if (existsSync(candidate))
            return candidate;
    }
    return undefined;
}
function interpreterFromScript(entry) {
    try {
        const real = realpathSync(entry);
        const stats = statSync(real);
        if (!stats.isFile() || stats.size > 65_536)
            return undefined;
        const firstLine = readFileSync(real, "utf-8").split(/\r?\n/, 1)[0] ?? "";
        if (!firstLine.startsWith("#!"))
            return undefined;
        const parts = firstLine.slice(2).trim().split(/\s+/).filter(Boolean);
        if (parts.length === 0)
            return undefined;
        if (parts[0].endsWith("/env") && parts[1])
            return parts[1];
        return parts[0];
    }
    catch {
        return undefined;
    }
}
function findVibePython() {
    const explicit = process.env.VIBE_PYTHON?.trim();
    if (explicit)
        return explicit;
    const acpBin = process.env.VIBE_ACP_BIN?.trim();
    if (acpBin) {
        const interpreter = interpreterFromScript(acpBin);
        if (interpreter)
            return interpreter;
    }
    for (const command of ["vibe-acp", "vibe"]) {
        const entry = findOnPath(command);
        if (!entry)
            continue;
        const interpreter = interpreterFromScript(entry);
        if (interpreter)
            return interpreter;
    }
    const uvToolDir = process.env.UV_TOOL_DIR?.trim() || join(homedir(), ".local", "share", "uv", "tools");
    const fallbacks = process.platform === "win32"
        ? [
            join(uvToolDir, "mistral-vibe", "Scripts", "python.exe"),
            join(uvToolDir, "mistral-vibe", "bin", "python"),
        ]
        : [join(uvToolDir, "mistral-vibe", "bin", "python")];
    return fallbacks.find((candidate) => existsSync(candidate));
}
function resolveIdTokenWithVibe(timeoutMs) {
    const python = findVibePython();
    if (!python)
        return Promise.resolve(undefined);
    return new Promise((resolve) => {
        execFile(python, ["-c", OIDC_RESOLVER_SCRIPT], {
            encoding: "utf-8",
            timeout: Math.min(Math.max(timeoutMs, 1000), OIDC_PYTHON_TIMEOUT_MS),
            maxBuffer: 65_536,
        }, (error, stdout) => {
            if (error) {
                resolve(undefined);
                return;
            }
            const line = stdout.split(/\r?\n/).find((entry) => entry.startsWith(OIDC_TOKEN_MARKER));
            const token = line?.slice(OIDC_TOKEN_MARKER.length).trim();
            resolve(token && token.split(".").length === 3 ? token : undefined);
        });
    });
}
function tenantHeadersFromEnv() {
    return {
        org: process.env.VIBE_CLI_OIDC_ORGANIZATION_ID?.trim() ?? "",
        workspace: process.env.VIBE_CLI_OIDC_WORKSPACE_ID?.trim() ?? "",
    };
}
function buildTenantHeaders(organizationId, workspaceId) {
    return {
        "x-external-organization-id": organizationId,
        ...(workspaceId ? { "x-external-workspace-id": workspaceId } : {}),
    };
}
function storedTenantHeaders(tokens, workspaceSelection) {
    const tenant = tokens.tenant;
    if (!tenant || tenant.selection !== workspaceSelection)
        return undefined;
    return buildTenantHeaders(tenant.organizationId, tenant.workspaceId || undefined);
}
async function discoverTenantHeaders(audience, idToken, workspaceSelection, timeoutMs, fetchImpl) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    const base = audience.replace(/\/+$/, "");
    try {
        for (let page = 0; page < OIDC_WORKSPACE_MAX_PAGES; page += 1) {
            const offset = page * OIDC_WORKSPACE_PAGE_SIZE;
            const response = await fetchImpl(`${base}/v1/users/me/workspaces?limit=${OIDC_WORKSPACE_PAGE_SIZE}&offset=${offset}`, {
                headers: { Accept: "application/json", Authorization: `Bearer ${idToken}` },
                redirect: "error",
                signal: controller.signal,
            });
            if (!response.ok)
                return undefined;
            const text = await readTextLimited(response, 200_000);
            const payload = JSON.parse(text);
            if (!payload || typeof payload !== "object" || Array.isArray(payload))
                return undefined;
            const workspaces = payload.workspaces;
            if (!Array.isArray(workspaces))
                return undefined;
            for (const entry of workspaces) {
                if (!entry || typeof entry !== "object" || Array.isArray(entry))
                    continue;
                const record = entry;
                const workspaceId = nonEmptyString(record.id);
                const organizationId = nonEmptyString(record.organization_id);
                if (!workspaceId || !organizationId)
                    continue;
                if (workspaceSelection && workspaceId !== workspaceSelection)
                    continue;
                return buildTenantHeaders(organizationId, workspaceId);
            }
            if (workspaces.length < OIDC_WORKSPACE_PAGE_SIZE)
                break;
        }
    }
    catch {
        return undefined;
    }
    finally {
        clearTimeout(timer);
    }
    return undefined;
}
/**
 * Authorization headers for Vibe's OIDC sign-in, when that is the active mode.
 *
 * Reads the stored OIDC bundle Vibe keeps in its OS keyring or
 * `$VIBE_HOME/oidc_tokens.json`. A fresh ID token is used as-is; an expired one
 * is refreshed through Vibe's own resolver so token rotation, locking and
 * validation stay in the CLI that owns the credential. The headers are only
 * ever sent to the Mistral API.
 */
export async function resolveVibeOidcHeaders(options = {}) {
    const config = resolveVibeOidcConfig();
    if (!config)
        return undefined;
    const persistedMechanism = readPersistedAuthMechanism();
    const enabledInEnv = oidcEnabledInEnv();
    const hasTokenFile = existsSync(join(vibeHomePath(), OIDC_TOKENS_FILE));
    // Avoid touching the OS keyring on every poll for API-key users: OIDC mode
    // leaves either a persisted mechanism, the rollout flag, or the file store.
    if (persistedMechanism !== "oidc" && !enabledInEnv && !hasTokenFile)
        return undefined;
    const stored = await readStoredOidcTokens();
    if (!stored && persistedMechanism !== "oidc" && !enabledInEnv)
        return undefined;
    if (stored &&
        (stored.issuer !== config.issuer ||
            stored.clientId !== config.clientId ||
            stored.audience !== config.audience)) {
        return undefined;
    }
    const timeoutMs = options.timeoutMs ?? 10_000;
    const fetchImpl = options.fetchImpl ?? fetch;
    let idToken;
    if (stored && isFresh(stored)) {
        idToken = stored.idToken;
    }
    else {
        idToken = await resolveIdTokenWithVibe(timeoutMs);
    }
    if (!idToken)
        return undefined;
    const selection = tenantHeadersFromEnv();
    let tenantHeaders;
    if (selection.org) {
        tenantHeaders = buildTenantHeaders(selection.org, selection.workspace || undefined);
    }
    else if (stored) {
        tenantHeaders = storedTenantHeaders(stored, selection.workspace);
    }
    if (!tenantHeaders) {
        tenantHeaders = await discoverTenantHeaders(config.audience, idToken, selection.workspace, timeoutMs, fetchImpl);
    }
    if (!tenantHeaders)
        return undefined;
    return {
        Authorization: `Bearer ${idToken}`,
        ...tenantHeaders,
    };
}
