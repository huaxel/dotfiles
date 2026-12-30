import { PROVIDER_MAP } from "./fetcher/index.js";
import { usageFetcherQuotaSource, type QuotaSnapshot } from "./quota.ts";
import type { UsageProviderRow } from "../contract.ts";

const EXTRA_PROVIDERS = ["vibe"] as const;
const CACHE_TTL_MS = 5 * 60 * 1000;

const LABELS: Readonly<Record<string, string>> = {
	claude: "Claude",
	codex: "Codex",
	"opencode-go": "OpenCode Go",
	"cline-pass": "Cline Pass",
	umans: "Umans",
	copilot: "GitHub Copilot",
	gemini: "Gemini",
	kimi: "Kimi",
	synthetic: "Synthetic",
	zai: "Z.AI",
	grok: "Grok",
	mistral: "Mistral",
	cursor: "Cursor",
	commandcode: "CommandCode",
	openference: "Openference",
	opendesign: "OpenDesign",
	"vercel-ai-gateway": "Vercel AI Gateway",
	vibe: "Vibe",
	antigravity: "Antigravity",
	fireworks: "Fireworks",
	routerplus: "RouterPlus",
	dl: "dl",
};

const cache = new Map<string, { at: number; snapshot: QuotaSnapshot }>();

function labelFor(provider: string): string {
	return LABELS[provider] ?? provider;
}

function providers(): string[] {
	return [...new Set([...Object.values(PROVIDER_MAP), ...EXTRA_PROVIDERS])].sort();
}

async function fetchSnapshot(provider: string, refresh: boolean): Promise<QuotaSnapshot> {
	const cached = cache.get(provider);
	if (!refresh && cached && Date.now() - cached.at < CACHE_TTL_MS) return cached.snapshot;
	let snapshot: QuotaSnapshot;
	try {
		const fetched = await usageFetcherQuotaSource.fetch(provider);
		snapshot = fetched ?? {
			provider,
			windows: [],
			error: "no quota adapter or credential for provider",
			fetchedAt: Date.now(),
		};
	} catch (error) {
		snapshot = {
			provider,
			windows: [],
			error: error instanceof Error ? error.message : String(error),
			fetchedAt: Date.now(),
		};
	}
	cache.set(provider, { at: Date.now(), snapshot });
	return snapshot;
}

export async function collectUsageRows(refresh = false): Promise<UsageProviderRow[]> {
	const rows = await Promise.all(
		providers().map(async (provider) => {
			const snapshot = await fetchSnapshot(provider, refresh);
			return {
				provider,
				label: labelFor(provider),
				windows: snapshot.windows.map((window) => ({
					label: window.label,
					usedPercent: typeof window.usedPercent === "number" && Number.isFinite(window.usedPercent) ? window.usedPercent : 0,
					...(window.resetsIn ? { resetsIn: window.resetsIn } : {}),
					...(window.resetsAt !== undefined ? { resetsAt: window.resetsAt } : {}),
					...(window.resetDescription !== undefined ? { resetDescription: window.resetDescription } : {}),
				})),
				...(snapshot.error ? { error: snapshot.error } : {}),
				...(typeof snapshot.fetchedAt === "number" ? { fetchedAt: snapshot.fetchedAt } : {}),
			} satisfies UsageProviderRow;
		}),
	);
	return rows.sort((a, b) => b.windows.length - a.windows.length || a.label.localeCompare(b.label));
}
