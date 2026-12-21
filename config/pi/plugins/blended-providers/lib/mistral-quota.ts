/**
 * Mistral quota adapter for the Vibe CLI/ACP access path.
 *
 * Mistral budgets cover two buckets: the API allowance and Vibe Code. Pi's
 * pi-vibe-acp provider keeps its valid plan key in Vibe's own ~/.vibe/.env
 * file, while auth.json may hold a stale key meant for the native Mistral
 * provider. This adapter reads the Vibe credential (environment or ~/.vibe/.env)
 * for the `vibe` meter; the native `mistral` meter stays on the shared usage
 * fetcher's auth resolution.
 */
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
	fetchMistralUsage,
	type QuotaSnapshot,
} from "./fetcher/index.js";

const DEFAULT_TIMEOUT_MS = 3_000;
const ENV_KEY = "MISTRAL_API_KEY";

interface MistralQuotaOptions {
	apiKeys?: readonly string[];
	timeoutMs?: number;
	fetchImpl?: typeof fetch;
}

/** Fetch live Mistral API/Vibe windows using Vibe's credentials. */
export async function fetchVibeMistralQuota(options: MistralQuotaOptions = {}): Promise<QuotaSnapshot | null> {
	const keys = options.apiKeys ?? resolveVibeMistralApiKeys();
	for (const apiKey of keys) {
		const snapshot = await fetchMistralUsage({
			apiKey,
			timeoutMs: options.timeoutMs ?? DEFAULT_TIMEOUT_MS,
			...(options.fetchImpl ? { fetchImpl: options.fetchImpl } : {}),
		});
		if (snapshot.windows.length > 0 && !snapshot.error) return snapshot;
	}
	return null;
}

/** Vibe credentials available to this process, deduplicated in priority order. */
export function resolveVibeMistralApiKeys(): string[] {
	const keys: string[] = [];
	const add = (value: string | undefined): void => {
		const trimmed = value?.trim();
		if (trimmed && !keys.includes(trimmed)) keys.push(trimmed);
	};
	add(process.env[ENV_KEY]);
	add(vibeMistralApiKey());
	return keys;
}

/** Read MISTRAL_API_KEY from the Vibe CLI env file, tolerating quotes and export. */
export function vibeMistralApiKey(
	envFile: string = join(process.env.VIBE_HOME?.trim() || join(homedir(), ".vibe"), ".env"),
): string | undefined {
	let content: string;
	try {
		content = readFileSync(envFile, "utf8");
	} catch {
		return undefined;
	}
	for (const line of content.split(/\r?\n/)) {
		const trimmed = line.trim();
		if (!trimmed || trimmed.startsWith("#")) continue;
		const withoutExport = trimmed.startsWith("export ") ? trimmed.slice("export ".length).trimStart() : trimmed;
		const separator = withoutExport.indexOf("=");
		if (separator < 0) continue;
		if (withoutExport.slice(0, separator).trim() !== ENV_KEY) continue;
		const raw = withoutExport.slice(separator + 1).trim();
		const unquoted =
			(raw.startsWith('"') && raw.endsWith('"')) || (raw.startsWith("'") && raw.endsWith("'"))
				? raw.slice(1, -1)
				: raw;
		const value = unquoted.trim();
		if (value) return value;
	}
	return undefined;
}
