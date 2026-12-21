import { fetchClaudeUsage } from "../claude/claude.js";
import { fetchCodexUsage } from "../codex/codex.js";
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
    cursor: "cursor",
    commandcode: "commandcode",
    openference: "openference",
};
export function detectProvider(providerId) {
    if (!providerId || typeof providerId !== "string")
        return null;
    const normalized = providerId.trim().toLowerCase();
    return PROVIDER_MAP[normalized] || PROVIDER_MAP[providerId] || null;
}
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
    cursor: () => fetchCursorUsage(),
    commandcode: () => fetchCommandCodeUsage(),
    openference: (options) => fetchOpenferenceUsage(options?.apiKey, options),
};
export async function fetchProviderUsage(providerIdOrAlias, options = {}) {
    const canonical = detectProvider(providerIdOrAlias);
    if (!canonical)
        return null;
    const fetcher = PROVIDER_FETCHERS[canonical];
    if (!fetcher)
        return null;
    try {
        return await fetcher(options);
    }
    catch (error) {
        return {
            provider: canonical,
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
