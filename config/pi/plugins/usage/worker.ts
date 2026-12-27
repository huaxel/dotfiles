import { bool, contribute, defineFacet, obj, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import * as fetcherModule from "./lib/fetcher/index.js";
import { usageFetcherQuotaSource, type QuotaSnapshot } from "./lib/quota.ts";
import { usagePlugin } from "./plugin.ts";

interface UsageWindow {
	label?: string;
	usedPercent?: number;
	resetsIn?: string;
	resetsAt?: string | number | null;
	resetDescription?: string | null;
}

interface UsageSnapshot {
	provider?: string;
	windows?: UsageWindow[];
	error?: string;
	fetchedAt?: number;
}

type UsageModule = {
	PROVIDER_MAP: Readonly<Record<string, string>>;
	detectProvider?: (name: string) => string;
	fetchProviderUsage: (provider: string, options?: Record<string, unknown>) => Promise<UsageSnapshot>;
};

let usageModulePromise: Promise<UsageModule> | null = null;
function loadUsage(): Promise<UsageModule> {
	if (usageModulePromise === null) {
		usageModulePromise = Promise.resolve(fetcherModule as unknown as UsageModule);
	}
	return usageModulePromise;
}

const EXTRA_PROVIDERS = ["opendesign", "vercel-ai-gateway", "vibe"] as const;
const EXTRA_ALIASES: Readonly<Record<string, string>> = {
	vercel: "vercel-ai-gateway",
	"vercel-ai-gateway": "vercel-ai-gateway",
	opendesign: "opendesign",
	vibe: "vibe",
};

function canonicalProviders(map: Readonly<Record<string, string>>): string[] {
	return [...new Set([...Object.values(map), ...EXTRA_PROVIDERS])].sort();
}

async function fetchUsage(usage: UsageModule, requested: string): Promise<UsageSnapshot | null | undefined> {
	const normalized = requested.trim().toLowerCase();
	const extra = EXTRA_ALIASES[normalized];
	if (extra !== undefined) {
		const snapshot = await usageFetcherQuotaSource.fetch(extra);
		return snapshot as QuotaSnapshot | null;
	}
	const provider = usage.detectProvider ? usage.detectProvider(requested) : requested;
	return usage.fetchProviderUsage(provider, {});
}

function formatWindow(window: UsageWindow): string {
	const label = window.label ?? "window";
	const parts: string[] = [];
	if (typeof window.usedPercent === "number" && Number.isFinite(window.usedPercent)) {
		parts.push(`${Math.round(window.usedPercent)}% used`);
	}
	if (window.resetDescription) parts.push(window.resetDescription);
	else if (window.resetsIn) parts.push(`resets in ${window.resetsIn}`);
	else if (typeof window.resetsAt === "number" && Number.isFinite(window.resetsAt)) {
		parts.push(`resets at ${new Date(window.resetsAt).toISOString()}`);
	} else if (typeof window.resetsAt === "string" && Number.isFinite(Date.parse(window.resetsAt))) {
		parts.push(`resets at ${new Date(window.resetsAt).toISOString()}`);
	}
	return `${label}: ${parts.length > 0 ? parts.join(" ") : "no detail"}`;
}

function formatSnapshot(snapshot: UsageSnapshot | null | undefined, requested: string): string {
	if (snapshot === null || snapshot === undefined) return `${requested}: no quota adapter or credential for provider`;
	const provider = snapshot.provider ?? requested;
	if (snapshot.error) {
		const windows = snapshot.windows ?? [];
		const details = windows.length > 0 ? `\n${windows.map(formatWindow).join("\n")}` : "";
		return `${provider}: ${snapshot.error}${details}`;
	}
	const windows = snapshot.windows ?? [];
	if (windows.length === 0) return `${provider}: no usage windows reported`;
	const when = typeof snapshot.fetchedAt === "number" ? ` (fetched ${new Date(snapshot.fetchedAt).toISOString()})` : "";
	return `${provider}${when}\n${windows.map(formatWindow).join("\n")}`;
}

function usageTool() {
	return defineTool({
		name: "provider_usage",
		direct: true,
		description:
			"Read current quota/usage windows for an AI provider. Accepted provider names include " +
			"opencode-go, claude, codex, copilot, gemini, kimi, synthetic, zai, grok, mistral, cursor, " +
			"commandcode, openference, cline-pass, umans, opendesign, vercel-ai-gateway and vibe " +
			"(aliases like anthropic, opencode, vercel and supergrok work). " +
			"Omit provider to list the accepted canonical names. Pass raw=true for the raw snapshot JSON.",
		parameters: obj({
			provider: opt(str()),
			raw: opt(bool()),
		}),
		execute: async (params) => {
			try {
				const usage = await loadUsage();
				const requested = params.provider?.trim();
				if (!requested) {
					return {
						output: [
							{
								type: "text" as const,
								text: `Supported providers: ${canonicalProviders(usage.PROVIDER_MAP).join(", ")}`,
							},
						],
					};
				}
				const snapshot = await fetchUsage(usage, requested);
				const raw = params.raw === true;
				return {
					output: [
						{
							type: "text" as const,
							text: raw ? JSON.stringify(snapshot, null, 2) : formatSnapshot(snapshot, requested),
						},
					],
				};
			} catch (error) {
				const detail = error instanceof Error ? error.message : String(error);
				return {
					output: [{ type: "text" as const, text: `provider_usage failed: ${detail}` }],
					isError: true,
				};
			}
		},
	});
}

export default defineFacet((host) => {
	contribute(host, usagePlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: usagePlugin.id("agent"),
				tools: [usageTool()],
			}),
		]);
	});
});
