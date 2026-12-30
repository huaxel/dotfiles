import { fetchClaudeUsage } from "../claude/claude.js";
import { fetchCodexUsage } from "../codex/codex.js";
import { fetchCodexUsageFromAppServer } from "../codex/app-server.js";
import { fetchClineUsage } from "../cline/cline.js";
import { fetchUmansUsage } from "../umans/umans.js";
import { fetchCopilotUsage } from "../copilot/copilot.js";
import { fetchGeminiUsage } from "../gemini/gemini.js";
import { fetchKimiUsage } from "../kimi/kimi.js";
import { fetchSyntheticUsage } from "../synthetic/synthetic.js";
import { fetchZaiUsage } from "../zai/zai.js";
import { fetchGrokUsage } from "../grok/grok.js";
import { fetchMistralUsage } from "../mistral/mistral.js";
import { fetchCursorUsage } from "../cursor/cursor.js";
import { fetchCommandCodeUsage } from "../commandcode/commandcode.js";
import { fetchOpenferenceUsage } from "../openference/openference.js";
import { fetchOpencodeGoUsage } from "../opencode-go/opencode-go.js";
import { fetchDlUsage } from "../dl/dl.js";
import { fetchVercelGatewayUsage } from "../vercel/vercel.js";
import { fetchAntigravityUsage } from "../antigravity/antigravity.js";
import { fetchFireworksUsage } from "../fireworks/fireworks.js";
import { fetchOpenDesignUsage } from "../opendesign/opendesign.js";
import { fetchRouterPlusUsage } from "../routerplus/routerplus.js";
import { safeError } from "../shared/format.js";
export const PROVIDER_MAP = {
    anthropic: "claude",
    "claude-bridge": "claude",
    claude: "claude",
    "openai-codex": "codex",
    codex: "codex",
    opencode: "opencode-go",
    "opencode-go": "opencode-go",
    "cline-pass": "cline-pass",
    clinepass: "cline-pass",
    umans: "umans",
    "github-copilot": "copilot",
    copilot: "copilot",
    "google-gemini-cli": "gemini",
    gemini: "gemini",
    "kimi-coding": "kimi",
    kimi: "kimi",
    synthetic: "synthetic",
    "synthetic.new": "synthetic",
    zai: "zai",
    "z.ai": "zai",
    "glm-coding-plan": "zai",
    grok: "grok",
    supergrok: "grok",
    "grok-cli": "grok",
    mistral: "mistral",
    "le-chat": "mistral",
    vibe: "mistral",
    "vibe-acp": "mistral",
    cursor: "cursor",
    commandcode: "commandcode",
    "command-code": "commandcode",
    openference: "openference",
    dl: "dl",
    directionallylocal: "dl",
    "vercel-ai-gateway": "vercel-ai-gateway",
    "vercel-gateway": "vercel-ai-gateway",
    vercel: "vercel-ai-gateway",
    antigravity: "antigravity",
    "google-antigravity": "antigravity",
    agy: "antigravity",
    fireworks: "fireworks",
    "fireworks-ai": "fireworks",
    opendesign: "opendesign",
    "open-design": "opendesign",
    routerplus: "routerplus",
    "router-plus": "routerplus",
};
export function detectProvider(providerId) {
    if (!providerId || typeof providerId !== "string")
        return null;
    const normalized = providerId.trim().toLowerCase();
    return PROVIDER_MAP[normalized] || PROVIDER_MAP[providerId] || null;
}
/** Provider names used in snapshots, matching each fetcher's own success shape. */
const PROVIDER_NAMES = {
    claude: "Claude",
    codex: "Codex",
    "opencode-go": "opencode-go",
    "cline-pass": "ClinePass",
    umans: "Umans",
    copilot: "Copilot",
    gemini: "Gemini",
    kimi: "Kimi Coding",
    synthetic: "Synthetic",
    zai: "z.ai",
    grok: "Grok",
    mistral: "Mistral",
    cursor: "Cursor",
    commandcode: "CommandCode",
    openference: "Openference",
    dl: "dl",
    "vercel-ai-gateway": "vercel-ai-gateway",
    antigravity: "antigravity",
    fireworks: "fireworks",
    opendesign: "opendesign",
    routerplus: "routerplus",
};
export const PROVIDER_FETCHERS = {
    claude: fetchClaudeUsage,
    codex: fetchCodexUsage,
    "opencode-go": fetchOpencodeGoUsage,
    "cline-pass": (options) => fetchClineUsage(options),
    umans: (options) => fetchUmansUsage(options),
    copilot: fetchCopilotUsage,
    gemini: fetchGeminiUsage,
    kimi: (options) => fetchKimiUsage(options),
    synthetic: fetchSyntheticUsage,
    zai: fetchZaiUsage,
    grok: fetchGrokUsage,
    mistral: (options) => fetchMistralUsage(options),
    cursor: (options) => fetchCursorUsage(options),
    commandcode: (options) => fetchCommandCodeUsage(options),
    openference: (options) => fetchOpenferenceUsage(options?.apiKey, options),
    dl: (options) => fetchDlUsage(options),
    "vercel-ai-gateway": (options) => fetchVercelGatewayUsage(options),
    antigravity: (options) => fetchAntigravityUsage(options),
    fireworks: (options) => fetchFireworksUsage(options),
    opendesign: (options) => fetchOpenDesignUsage(options),
    routerplus: (options) => fetchRouterPlusUsage(options),
};
export async function fetchProviderUsage(providerIdOrAlias, options = {}) {
    const canonical = detectProvider(providerIdOrAlias);
    if (!canonical)
        return null;
    const fetcher = PROVIDER_FETCHERS[canonical];
    if (!fetcher)
        return null;
    try {
        // The local CLI reports the same windows plus credits and banked resets,
        // using its own login instead of a token scraped from auth.json. It is
        // opt-in because it spawns a process and needs the CLI installed.
        if (canonical === "codex" && options.codexSource === "app-server") {
            return await fetchCodexUsageFromAppServer(options);
        }
        return await fetcher(options);
    }
    catch (error) {
        return {
            provider: PROVIDER_NAMES[canonical] ?? canonical,
            windows: [],
            error: safeError(error),
            fetchedAt: Date.now(),
        };
    }
}
/** Fetch several providers concurrently; unknown providers are omitted and failures remain isolated. */
export async function fetchAllProviderUsage(providerIds, options = {}) {
    const results = await Promise.all(providerIds.map((providerId) => fetchProviderUsage(providerId, options)));
    return results.filter((result) => result !== null);
}
export const fetchQuota = fetchProviderUsage;
