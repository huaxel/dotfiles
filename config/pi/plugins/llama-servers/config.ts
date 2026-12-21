import fs from "node:fs";
import os from "node:os";
import path from "node:path";

export interface LlamaServer {
	id: string;
	name: string;
	url: string;
	apiKey?: string;
	hosts?: string[];
}

function configPath(): string {
	const override = process.env.PI_LLAMA_SERVERS_CONFIG?.trim();
	if (override) return override.startsWith("~") ? path.join(os.homedir(), override.slice(1)) : override;
	const agentDir = process.env.PI_CODING_AGENT_DIR?.trim() || path.join(os.homedir(), "dotfiles/pi/agent");
	return path.join(agentDir, "llama-servers.json");
}

function normalizeUrl(value: string): string {
	return value.trim().replace(/\/+$/, "").replace(/\/v1$/i, "");
}

export function loadLlamaServers(): LlamaServer[] {
	let raw: unknown;
	try {
		raw = JSON.parse(fs.readFileSync(configPath(), "utf8"));
	} catch {
		return [];
	}
	const entries = (raw as { servers?: unknown } | null)?.servers;
	if (!Array.isArray(entries)) return [];
	const out: LlamaServer[] = [];
	const seen = new Set<string>();
	for (const entry of entries) {
		if (typeof entry !== "object" || entry === null) continue;
		const item = entry as { id?: unknown; name?: unknown; url?: unknown; apiKey?: unknown; hosts?: unknown };
		if (typeof item.id !== "string" || !item.id.trim()) continue;
		const id = item.id.trim();
		if (id === "llama.cpp" || seen.has(id)) continue;
		if (!/^[a-zA-Z0-9_-]+$/.test(id)) continue;
		if (typeof item.url !== "string" || !/^https?:\/\//i.test(item.url.trim())) continue;
		const url = normalizeUrl(item.url);
		if (!url) continue;
		seen.add(id);
		out.push({
			id,
			name: typeof item.name === "string" && item.name.trim() ? item.name.trim() : id,
			url,
			apiKey: typeof item.apiKey === "string" && item.apiKey ? item.apiKey : undefined,
			hosts: Array.isArray(item.hosts) ? item.hosts.filter((h): h is string => typeof h === "string") : undefined,
		});
	}
	return out;
}
