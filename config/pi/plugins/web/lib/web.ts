import { execFile } from "node:child_process";
import { fetchTranscript } from "./youtube-transcript/index.js";
import { promisify } from "node:util";
import fs from "node:fs/promises";
import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { getDocumentProxy } from "./unpdf/index.mjs";

const SEARCH_URL = "https://html.duckduckgo.com/html/";
const USER_AGENT = "Mozilla/5.0 (compatible; pi-roam-local-web/0.1; +https://pi.dev/roam)";
const DEFAULT_TIMEOUT_MS = 30_000;
const MAX_FETCH_CHARS = 100_000;

export interface SearchResult {
	title: string;
	url: string;
	snippet: string;
}

function normalizeCount(value: number | undefined): number {
	if (typeof value !== "number" || !Number.isFinite(value)) return 5;
	return Math.max(1, Math.min(20, Math.floor(value)));
}

function normalizeDomain(value: string): string | null {
	let input = value.trim().toLowerCase();
	if (!input) return null;
	if (input.startsWith("-")) input = input.slice(1).trim();
	if (!input) return null;
	try {
		const parsed = input.includes("://") ? new URL(input) : new URL(`https://${input}`);
		input = parsed.hostname;
	} catch {
		input = input.split("/")[0]?.split(":")[0] ?? "";
	}
	input = input.replace(/^\.+|\.+$/g, "");
	return /^[a-z0-9][a-z0-9.-]*\.[a-z]{2,}$/i.test(input) ? input : null;
}

function matchesDomainFilters(url: string, filters: { allowed: string[]; blocked: string[] }): boolean {
	if (filters.allowed.length === 0 && filters.blocked.length === 0) return true;
	let hostname: string;
	try {
		hostname = new URL(url).hostname.toLowerCase();
	} catch {
		return false;
	}
	const hostMatches = (domain: string) => hostname === domain || hostname.endsWith(`.${domain}`);
	if (filters.allowed.length > 0 && !filters.allowed.some(hostMatches)) return false;
	return !filters.blocked.some(hostMatches);
}

const ENTITY_MAP: Record<string, string> = {
	amp: "&",
	lt: "<",
	gt: ">",
	quot: '"',
	apos: "'",
	nbsp: " ",
	"#39": "'",
};
export function decodeEntities(input: string): string {
	return input
		.replace(/&#x([0-9a-f]+);/gi, (_m, hex) => {
			const code = Number.parseInt(hex, 16);
			return Number.isFinite(code) ? String.fromCodePoint(code) : _m;
		})
		.replace(/&#(\d+);/g, (_m, dec) => {
			const code = Number.parseInt(dec, 10);
			return Number.isFinite(code) ? String.fromCodePoint(code) : _m;
		})
		.replace(/&([a-z]+);/gi, (m, name) => ENTITY_MAP[name.toLowerCase()] ?? m);
}

function decodeResultUrl(href: string): string | null {
	try {
		const link = new URL(href, "https://duckduckgo.com");
		const destination = link.searchParams.get("uddg") ?? link.href;
		const url = new URL(destination);
		return url.protocol === "http:" || url.protocol === "https:" ? url.href : null;
	} catch {
		return null;
	}
}

function stripTags(html: string): string {
	return decodeEntities(html.replace(/<[^>]*>/g, " ")).replace(/\s+/g, " ").trim();
}

export async function searchDuckDuckGo(
	query: string,
	options: { numResults?: number; domainFilter?: string[]; recencyFilter?: string; timeoutMs?: number } = {},
): Promise<SearchResult[]> {
	const url = new URL(SEARCH_URL);
	url.searchParams.set("q", query);
	const filters = { allowed: [] as string[], blocked: [] as string[] };
	for (const raw of options.domainFilter ?? []) {
		const domain = normalizeDomain(raw);
		if (!domain) continue;
		(raw.trim().startsWith("-") ? filters.blocked : filters.allowed).push(domain);
	}
	const timeout = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
	const response = await fetch(url, {
		headers: { Accept: "text/html", "User-Agent": USER_AGENT },
		signal: AbortSignal.timeout(timeout),
	});
	if (!response.ok) {
		const body = await response.text();
		throw new Error(`DuckDuckGo search error ${response.status}: ${body.slice(0, 300)}`);
	}
	const html = await response.text();
	const limit = normalizeCount(options.numResults);
	const results: SearchResult[] = [];
	const anchorRe = /<a\b[^>]*class="[^"]*\bresult__a\b[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi;
	const anchors: Array<{ index: number; url: string; title: string }> = [];
	for (const match of html.matchAll(anchorRe)) {
		const resultUrl = decodeResultUrl(decodeEntities(match[1]));
		const title = stripTags(match[2]);
		if (!resultUrl || !title) continue;
		anchors.push({ index: match.index ?? 0, url: resultUrl, title });
	}
	for (let i = 0; i < anchors.length; i++) {
		const anchor = anchors[i];
		if (!matchesDomainFilters(anchor.url, filters)) continue;
		const nextIndex = anchors[i + 1]?.index ?? html.length;
		const segment = html.slice(anchor.index, nextIndex);
		const snippetMatch = segment.match(/<(?:a|div|span)\b[^>]*class="[^"]*\bresult__snippet\b[^"]*"[^>]*>([\s\S]*?)<\/(?:a|div|span)>/i);
		const snippet = snippetMatch ? stripTags(snippetMatch[1]) : "";
		results.push({ title: anchor.title, url: anchor.url, snippet });
		if (results.length >= limit) break;
	}
	return results;
}


function recencyStartDate(filter: string | undefined): string | undefined {
	if (!filter) return undefined;
	const now = new Date();
	const offsets: Record<string, number> = { day: 1, week: 7, month: 30, year: 365 };
	const days = offsets[filter];
	if (!days) return undefined;
	return new Date(now.getTime() - days * 86400000).toISOString();
}

function mapDomainFilter(domainFilter: string[] | undefined): { includeDomains?: string[]; excludeDomains?: string[] } {
	if (!domainFilter?.length) return {};
	const includeDomains = domainFilter.filter((d) => !d.startsWith("-") && d.trim()).map((d) => d.trim());
	const excludeDomains = domainFilter.filter((d) => d.startsWith("-")).map((d) => d.slice(1).trim()).filter(Boolean);
	return {
		...(includeDomains.length ? { includeDomains } : {}),
		...(excludeDomains.length ? { excludeDomains } : {}),
	};
}

export async function searchExa(
	query: string,
	options: { numResults?: number; domainFilter?: string[]; recencyFilter?: string; timeoutMs?: number; apiKey?: string } = {},
): Promise<SearchResult[]> {
	const apiKey = options.apiKey ?? process.env.EXA_API_KEY;
	if (!apiKey) throw new Error("EXA_API_KEY is not set");
	const startDate = recencyStartDate(options.recencyFilter);
	const body = {
		query,
		type: "auto",
		numResults: normalizeCount(options.numResults),
		...mapDomainFilter(options.domainFilter),
		...(startDate ? { startPublishedDate: startDate } : {}),
		contents: { text: { maxCharacters: 1000 }, highlights: true },
	};
	const response = await fetch("https://api.exa.ai/search", {
		method: "POST",
		headers: { "x-api-key": apiKey, "Content-Type": "application/json" },
		body: JSON.stringify(body),
		signal: AbortSignal.timeout(options.timeoutMs ?? DEFAULT_TIMEOUT_MS),
	});
	const text = await response.text();
	if (!response.ok) throw new Error(`Exa search error ${response.status}: ${text.slice(0, 300)}`);
	const data = JSON.parse(text) as {
		results?: Array<{ title?: string; url?: string; text?: string; highlights?: string[]; summary?: string }>;
	};
	return (data.results ?? [])
		.filter((r) => r.url)
		.map((r) => {
			const highlight = Array.isArray(r.highlights) ? r.highlights.join("\n").trim() : "";
			const snippet = (highlight || r.summary || r.text || "").replace(/\s+/g, " ").trim().slice(0, 800);
			return { title: r.title || r.url || "", url: r.url as string, snippet };
		})
		.slice(0, normalizeCount(options.numResults));
}

export async function searchBrave(
	query: string,
	options: { numResults?: number; domainFilter?: string[]; recencyFilter?: string; timeoutMs?: number; apiKey?: string } = {},
): Promise<SearchResult[]> {
	const apiKey = options.apiKey ?? process.env.BRAVE_API_KEY;
	if (!apiKey) throw new Error("BRAVE_API_KEY is not set");
	const url = new URL("https://api.search.brave.com/res/v1/web/search");
	let q = query;
	for (const domain of options.domainFilter ?? []) {
		const clean = domain.trim();
		if (!clean) continue;
		q += clean.startsWith("-") ? ` -site:${clean.slice(1)}` : ` site:${clean}`;
	}
	url.searchParams.set("q", q);
	url.searchParams.set("count", String(normalizeCount(options.numResults)));
	url.searchParams.set("safesearch", "moderate");
	if (options.recencyFilter) {
		const freshness: Record<string, string> = { day: "pd", week: "pw", month: "pm", year: "py" };
		if (freshness[options.recencyFilter]) url.searchParams.set("freshness", freshness[options.recencyFilter]);
	}
	const response = await fetch(url, {
		headers: { "X-Subscription-Token": apiKey, Accept: "application/json" },
		signal: AbortSignal.timeout(options.timeoutMs ?? DEFAULT_TIMEOUT_MS),
	});
	const text = await response.text();
	if (!response.ok) throw new Error(`Brave search error ${response.status}: ${text.slice(0, 300)}`);
	const data = JSON.parse(text) as {
		web?: { results?: Array<{ title?: string; url?: string; description?: string }> };
	};
	return (data.web?.results ?? [])
		.filter((r) => r.url)
		.map((r) => ({ title: stripTags(r.title || r.url || ""), url: r.url as string, snippet: stripTags(r.description || "") }))
		.slice(0, normalizeCount(options.numResults));
}


export async function searchFirecrawl(
	query: string,
	options: { numResults?: number; domainFilter?: string[]; timeoutMs?: number; apiKey?: string } = {},
): Promise<SearchResult[]> {
	const apiKey = options.apiKey ?? process.env.FIRECRAWL_API_KEY;
	if (!apiKey) throw new Error("FIRECRAWL_API_KEY is not set");
	const baseUrl = (process.env.FIRECRAWL_BASE_URL?.trim() || "https://api.firecrawl.dev").replace(/\/+$/, "");
	let q = query;
	for (const domain of options.domainFilter ?? []) {
		const clean = domain.trim();
		if (!clean) continue;
		q += clean.startsWith("-") ? ` -site:${clean.slice(1)}` : ` site:${clean}`;
	}
	const response = await fetch(`${baseUrl}/v2/search`, {
		method: "POST",
		headers: {
			Authorization: `Bearer ${apiKey}`,
			"Content-Type": "application/json",
		},
		body: JSON.stringify({ query: q, limit: normalizeCount(options.numResults) }),
		signal: AbortSignal.timeout(options.timeoutMs ?? DEFAULT_TIMEOUT_MS),
	});
	const text = await response.text();
	if (!response.ok) throw new Error(`Firecrawl search error ${response.status}: ${text.slice(0, 300)}`);
	const data = JSON.parse(text) as {
		success?: boolean;
		data?: { web?: Array<{ title?: string; url?: string; description?: string }> };
	};
	if (data.success === false) throw new Error("Firecrawl search failed");
	return (data.data?.web ?? [])
		.filter((item) => item.url)
		.map((item) => ({
			title: stripTags(item.title || item.url || ""),
			url: item.url as string,
			snippet: stripTags(item.description || ""),
		}))
		.slice(0, normalizeCount(options.numResults));
}

export interface WebSearchOptions {
	numResults?: number;
	domainFilter?: string[];
	recencyFilter?: string;
	timeoutMs?: number;
	provider?: string;
}

export async function webSearch(query: string, options: WebSearchOptions = {}): Promise<{ results: SearchResult[]; provider: string }> {
	const errors: string[] = [];
	const requested = options.provider?.toLowerCase();
	const order = requested && requested !== "auto" ? [requested] : ["exa", "brave", "firecrawl", "duckduckgo"];
	for (const provider of order) {
		try {
			let results: SearchResult[];
			if (provider === "exa") results = await searchExa(query, options);
			else if (provider === "brave") results = await searchBrave(query, options);
			else if (provider === "firecrawl") results = await searchFirecrawl(query, options);
			else if (provider === "duckduckgo" || provider === "ddg") results = await searchDuckDuckGo(query, options);
			else throw new Error(`Unknown search provider: ${provider}`);
			if (results.length > 0) return { results, provider };
			errors.push(`${provider}: no results`);
		} catch (error) {
			errors.push(`${provider}: ${error instanceof Error ? error.message : String(error)}`);
		}
	}
	throw new Error(errors.join("; ") || "No search provider available");
}

function htmlToText(html: string): string {
	let text = html
		.replace(/<!--[\s\S]*?-->/g, " ")
		.replace(/<(script|style|noscript|svg|template)\b[^>]*>[\s\S]*?<\/\1>/gi, " ")
		.replace(/<br\s*\/?>/gi, "\n")
		.replace(/<\/(p|div|section|article|header|footer|main|aside|nav|tr|table|ul|ol|blockquote|pre)>/gi, "\n")
		.replace(/<(h[1-6])\b[^>]*>/gi, "\n\n$1: ")
		.replace(/<\/(h[1-6])>/gi, "\n")
		.replace(/<li\b[^>]*>/gi, "\n- ")
		.replace(/<\/(li)>/gi, "\n")
		.replace(/<td\b[^>]*>/gi, "\t")
		.replace(/<[^>]+>/g, " ");
	text = decodeEntities(text)
		.replace(/[ \t]+\n/g, "\n")
		.replace(/\n[ \t]+/g, "\n")
		.replace(/[ \t]{2,}/g, " ")
		.replace(/\n{3,}/g, "\n\n")
		.replace(/\n\s*\n\s*\n/g, "\n\n")
		.trim();
	return text;
}

function extractTitle(html: string): string | undefined {
	const match = html.match(/<title\b[^>]*>([\s\S]*?)<\/title>/i);
	return match ? stripTags(match[1]) || undefined : undefined;
}


const runExecFile = promisify(execFile);


interface YoutubeRef {
	readonly videoId: string;
	readonly url: string;
}

function youtubeRef(input: URL): YoutubeRef | undefined {
	const host = input.hostname.toLowerCase().replace(/^www\./, "").replace(/^m\./, "");
	let videoId: string | undefined;
	if (host === "youtu.be") {
		videoId = input.pathname.split("/").filter(Boolean)[0];
	} else if (host === "youtube.com" || host === "music.youtube.com") {
		if (input.pathname === "/watch") videoId = input.searchParams.get("v") ?? undefined;
		else {
			const match = /^\/(?:shorts|live|embed|v)\/([^/?#]+)/.exec(input.pathname);
			videoId = match?.[1];
		}
	}
	if (!videoId || !/^[A-Za-z0-9_-]{11}$/.test(videoId)) return undefined;
	return { videoId, url: `https://www.youtube.com/watch?v=${videoId}` };
}

function formatTimestamp(seconds: number): string {
	const total = Math.max(0, Math.floor(seconds));
	const h = Math.floor(total / 3600);
	const m = Math.floor((total % 3600) / 60);
	const s = total % 60;
	return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}` : `${m}:${String(s).padStart(2, "0")}`;
}

async function fetchYoutubeTranscript(
	videoId: string,
	timeoutMs: number,
	maxChars: number,
): Promise<FetchedPage> {
	const watchUrl = `https://www.youtube.com/watch?v=${videoId}`;
	const timeout = new Promise<never>((_, reject) =>
		setTimeout(() => reject(new Error("YouTube transcript timed out")), timeoutMs),
	);
	const segments = await Promise.race([fetchTranscript(videoId), timeout]);
	if (!segments || segments.length === 0) throw new Error("Transcript empty");
	let title: string | undefined;
	try {
		const meta = await fetch(`https://www.youtube.com/oembed?url=${encodeURIComponent(watchUrl)}&format=json`, {
			signal: AbortSignal.timeout(Math.min(timeoutMs, 8000)),
		});
		if (meta.ok) {
			const data = (await meta.json()) as { title?: unknown };
			if (typeof data.title === "string" && data.title.trim()) title = data.title.trim();
		}
	} catch {
		// title is optional
	}
	const lines = segments.map((segment) => `[${formatTimestamp(segment.offset / 1000)}] ${segment.text.replace(/\s+/g, " ").trim()}`);
	let content = [
		`# ${title ?? `YouTube ${videoId}`}`,
		"",
		`URL: ${watchUrl}`,
		...(segments[0]?.lang ? [`Language: ${segments[0].lang}`] : []),
		"",
		"## Transcript",
		"",
		lines.join("\n"),
	].join("\n");
	const truncated = content.length > maxChars;
	if (truncated) content = `${content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${content.length} chars]`;
	return {
		url: watchUrl,
		finalUrl: watchUrl,
		status: 200,
		contentType: "text/plain",
		title,
		content,
		truncated,
	};
}

interface GithubRepoRef {
	readonly owner: string;
	readonly repo: string;
	readonly url: string;
}

function githubRepoRef(url: URL): GithubRepoRef | undefined {
	const host = url.hostname.toLowerCase();
	if (host !== "github.com" && host !== "www.github.com") return undefined;
	const parts = url.pathname.split("/").filter(Boolean);
	if (parts.length !== 2) return undefined;
	const owner = parts[0]!;
	const repo = parts[1]!.replace(/\.git$/i, "");
	if (!/^[A-Za-z0-9_.-]+$/.test(owner) || !/^[A-Za-z0-9_.-]+$/.test(repo)) return undefined;
	return { owner, repo, url: `https://github.com/${owner}/${repo}` };
}

async function ensureGithubRepo(ref: GithubRepoRef, timeoutMs: number): Promise<string> {
	const cacheRoot = process.env.XDG_CACHE_HOME?.trim() || path.join(os.homedir(), ".cache");
	const dir = path.join(cacheRoot, "pi-roam", "web-repos", ref.owner, ref.repo);
	const env = { ...process.env, GIT_TERMINAL_PROMPT: "0" };
	await fs.mkdir(path.dirname(dir), { recursive: true });
	if (!existsSync(path.join(dir, ".git"))) {
		await fs.rm(dir, { recursive: true, force: true });
		try {
			await runExecFile("git", ["clone", "--depth", "1", "--single-branch", `${ref.url}.git`, dir], {
				timeout: timeoutMs,
				windowsHide: true,
				env,
			});
		} catch {
			await fs.rm(dir, { recursive: true, force: true });
			await runExecFile("gh", ["repo", "clone", `${ref.owner}/${ref.repo}`, dir, "--", "--depth", "1"], {
				timeout: timeoutMs,
				windowsHide: true,
				env,
			});
		}
	} else {
		// Refresh a cached clone best-effort; offline or read-only caches still answer with the existing tree.
		try {
			await runExecFile("git", ["-C", dir, "fetch", "--depth", "1", "origin"], {
				timeout: Math.min(timeoutMs, 30000),
				windowsHide: true,
				env,
			});
			await runExecFile("git", ["-C", dir, "reset", "--hard", "FETCH_HEAD"], {
				timeout: 10000,
				windowsHide: true,
				env,
			});
		} catch {
			// existing clone is still useful
		}
	}
	return dir;
}


interface GithubIssueRef {
	readonly owner: string;
	readonly repo: string;
	readonly number: number;
	readonly kind: "issue" | "pull";
	readonly url: string;
}

function githubIssueRef(url: URL): GithubIssueRef | undefined {
	const host = url.hostname.toLowerCase();
	if (host !== "github.com" && host !== "www.github.com") return undefined;
	const parts = url.pathname.split("/").filter(Boolean);
	if (parts.length < 4) return undefined;
	const [owner, repo, kindPath, numberText] = parts;
	if (!owner || !repo || !numberText || !/^[A-Za-z0-9_.-]+$/.test(owner) || !/^[A-Za-z0-9_.-]+$/.test(repo)) return undefined;
	if (kindPath !== "issues" && kindPath !== "pull") return undefined;
	if (!/^[0-9]+$/.test(numberText)) return undefined;
	return {
		owner,
		repo,
		number: Number(numberText),
		kind: kindPath === "pull" ? "pull" : "issue",
		url: `https://github.com/${owner}/${repo}/${kindPath}/${numberText}`,
	};
}

async function ghApiJson<T>(endpoint: string, timeoutMs: number): Promise<T> {
	const { stdout } = await runExecFile("gh", ["api", endpoint], {
		timeout: timeoutMs,
		windowsHide: true,
		maxBuffer: 16 * 1024 * 1024,
		env: { ...process.env, GH_PROMPT_DISABLED: "1", GH_NO_UPDATE_NOTIFIER: "1" },
	});
	return JSON.parse(stdout) as T;
}

async function fetchGithubIssuePage(
	ref: GithubIssueRef,
	timeoutMs: number,
	maxChars: number,
): Promise<FetchedPage> {
	const base = `repos/${ref.owner}/${ref.repo}`;
	const issue = await ghApiJson<{
		title?: string;
		body?: string | null;
		state?: string;
		user?: { login?: string };
		created_at?: string;
		html_url?: string;
		pull_request?: unknown;
	}>(`${base}/issues/${ref.number}`, Math.min(timeoutMs, 30_000));
	const comments = await ghApiJson<Array<{
		user?: { login?: string };
		body?: string | null;
		created_at?: string;
	}>>(`${base}/issues/${ref.number}/comments?per_page=100`, Math.min(timeoutMs, 30_000)).catch(() => []);
	let reviewComments: Array<{ user?: { login?: string }; body?: string | null; created_at?: string; path?: string; line?: number | null }> = [];
	if (ref.kind === "pull") {
		reviewComments = await ghApiJson<Array<{ user?: { login?: string }; body?: string | null; created_at?: string; path?: string; line?: number | null }>>(
			`${base}/pulls/${ref.number}/comments?per_page=100`,
			Math.min(timeoutMs, 30_000),
		).catch(() => []);
	}
	const lines: string[] = [
		`# ${issue.title ?? `${ref.owner}/${ref.repo} #${ref.number}`}`,
		"",
		`URL: ${issue.html_url ?? ref.url}`,
		`State: ${issue.state ?? "unknown"}`,
		`Author: ${issue.user?.login ?? "unknown"}${issue.created_at ? ` (${issue.created_at})` : ""}`,
		"",
		issue.body?.trim() ? issue.body.trim() : "(no body)",
	];
	if (comments.length > 0) {
		lines.push("", `## Comments (${comments.length})`);
		for (const comment of comments) {
			lines.push("", `### ${comment.user?.login ?? "unknown"}${comment.created_at ? ` (${comment.created_at})` : ""}`, "", comment.body?.trim() || "(empty)");
		}
	}
	if (reviewComments.length > 0) {
		lines.push("", `## Review comments (${reviewComments.length})`);
		for (const comment of reviewComments) {
			const where = comment.path ? ` on ${comment.path}${comment.line ? `:${comment.line}` : ""}` : "";
			lines.push("", `### ${comment.user?.login ?? "unknown"}${where}${comment.created_at ? ` (${comment.created_at})` : ""}`, "", comment.body?.trim() || "(empty)");
		}
	}
	let content = lines.join("\n");
	const truncated = content.length > maxChars;
	if (truncated) content = `${content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${content.length} chars]`;
	return {
		url: ref.url,
		finalUrl: issue.html_url ?? ref.url,
		status: 200,
		contentType: "text/markdown",
		title: issue.title,
		content,
		truncated,
	};
}

async function fetchGithubRepoPage(
	ref: GithubRepoRef,
	timeoutMs: number,
	maxChars: number,
): Promise<FetchedPage> {
	const dir = await ensureGithubRepo(ref, timeoutMs);
	let entries: string[] = [];
	try {
		const dirents = await fs.readdir(dir, { withFileTypes: true });
		entries = dirents
			.filter((entry) => entry.name !== ".git")
			.sort((a, b) => Number(b.isDirectory()) - Number(a.isDirectory()) || a.name.localeCompare(b.name))
			.map((entry) => `${entry.name}${entry.isDirectory() ? "/" : ""}`)
			.slice(0, 80);
	} catch {
		// listing is optional
	}
	let readme = "";
	try {
		const dirents = await fs.readdir(dir, { withFileTypes: true });
		const readmeEntry = dirents.find((entry) => entry.isFile() && /^readme(?:\.[a-z0-9]+)?$/i.test(entry.name));
		if (readmeEntry) {
			const text = await fs.readFile(path.join(dir, readmeEntry.name), "utf8");
			readme = text.slice(0, 6000).trim();
		}
	} catch {
		// readme is optional
	}
	const lines = [
		`Cloned GitHub repository locally: ${ref.url}`,
		"",
		`Local path: ${dir}`,
		"",
		"Top-level entries:",
		...(entries.length > 0 ? entries.map((entry) => `- ${entry}`) : ["(empty or unreadable)"]),
	];
	if (readme) lines.push("", "README (first 6000 chars):", "", readme);
	let content = lines.join("\n");
	const truncated = content.length > maxChars;
	if (truncated) content = `${content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${content.length} chars]`;
	return {
		url: ref.url,
		finalUrl: ref.url,
		status: 200,
		contentType: "application/x-git-repository",
		title: `${ref.owner}/${ref.repo}`,
		content,
		truncated,
	};
}

export interface FetchedPage {
	url: string;
	finalUrl: string;
	status: number;
	contentType: string;
	title?: string;
	content: string;
	truncated: boolean;
	error?: string;
	image?: { readonly data: string; readonly mimeType: string };
}


async function extractPdfText(
	buffer: ArrayBuffer,
	maxPages = 100,
): Promise<{ title?: string; content: string; pages: number; truncated: boolean }> {
	const pdf = await getDocumentProxy(new Uint8Array(buffer));
	try {
		let title: string | undefined;
		try {
			const metadata = await pdf.getMetadata();
			const info = metadata.info && typeof metadata.info === "object"
				? metadata.info as Record<string, unknown>
				: undefined;
			if (typeof info?.Title === "string" && info.Title.trim()) title = info.Title.trim();
		} catch {
			// metadata is optional
		}
		const pages = pdf.numPages;
		const limit = Math.min(pages, maxPages);
		const body: string[] = [];
		for (let pageNumber = 1; pageNumber <= limit; pageNumber += 1) {
			const page = await pdf.getPage(pageNumber);
			const textContent = await page.getTextContent();
			const pageText = textContent.items
				.map((item: unknown) => (item as { str?: string }).str ?? "")
				.join(" ")
				.replace(/\s+/g, " ")
				.trim();
			if (!pageText) continue;
			if (body.length > 0) body.push("", `<!-- Page ${pageNumber} -->`, "");
			body.push(pageText);
		}
		const content = body.join("\n").trim();
		return { title, content, pages, truncated: pages > limit };
	} finally {
		await pdf.destroy?.();
	}
}


export async function firecrawlScrape(
	url: string,
	timeoutMs = 30_000,
): Promise<{ title?: string; content: string } | undefined> {
	const apiKey = process.env.FIRECRAWL_API_KEY?.trim();
	if (!apiKey) return undefined;
	const baseUrl = (process.env.FIRECRAWL_BASE_URL?.trim() || "https://api.firecrawl.dev").replace(/\/+$/, "");
	try {
		const response = await fetch(`${baseUrl}/v2/scrape`, {
			method: "POST",
			headers: {
				Authorization: `Bearer ${apiKey}`,
				"Content-Type": "application/json",
			},
			body: JSON.stringify({ url, formats: ["markdown"], onlyMainContent: true }),
			signal: AbortSignal.timeout(Math.min(timeoutMs, 30_000)),
		});
		if (!response.ok) return undefined;
		const data = (await response.json()) as {
			success?: boolean;
			data?: { markdown?: unknown; title?: unknown; metadata?: { title?: unknown } };
		};
		if (data.success === false) return undefined;
		const content = typeof data.data?.markdown === "string" ? data.data.markdown : undefined;
		if (!content || !content.trim()) return undefined;
		const title =
			typeof data.data?.title === "string" && data.data.title.trim()
				? data.data.title.trim()
				: typeof data.data?.metadata?.title === "string" && data.data.metadata.title.trim()
					? data.data.metadata.title.trim()
					: undefined;
		return { title, content };
	} catch {
		return undefined;
	}
}

export async function fetchPage(
	url: string,
	options: { mode?: "readable" | "raw"; timeoutMs?: number; maxChars?: number } = {},
): Promise<FetchedPage> {
	const mode = options.mode ?? "readable";
	const timeout = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
	const maxChars = options.maxChars ?? MAX_FETCH_CHARS;
	let parsed: URL;
	try {
		parsed = new URL(url);
		if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
			throw new Error("Only http(s) URLs are supported");
		}
	} catch (error) {
		if (mode !== "raw") {
			const scraped = await firecrawlScrape(url, timeout);
			if (scraped !== undefined) {
				const content = scraped.content.length > maxChars
					? `${scraped.content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${scraped.content.length} chars]`
					: scraped.content;
				return {
					url,
					finalUrl: url,
					status: 200,
					contentType: "text/markdown",
					title: scraped.title,
					content,
					truncated: scraped.content.length > maxChars,
				};
			}
		}
		return {
			url,
			finalUrl: url,
			status: 0,
			contentType: "",
			content: "",
			truncated: false,
			error: error instanceof Error ? error.message : String(error),
		};
	}
	if (mode !== "raw") {
		const youtube = youtubeRef(parsed);
		if (youtube) {
			try {
				return await fetchYoutubeTranscript(youtube.videoId, Math.max(timeout, 30_000), maxChars);
			} catch {
				// fall through to the HTML page when captions are unavailable
			}
		}
		const issue = githubIssueRef(parsed);
		if (issue) {
			try {
				return await fetchGithubIssuePage(issue, Math.max(timeout, 30_000), maxChars);
			} catch {
				// fall through to the HTML page when gh auth/network is unavailable
			}
		}
		const repo = githubRepoRef(parsed);
		if (repo) {
			try {
				return await fetchGithubRepoPage(repo, Math.max(timeout, 30_000), maxChars);
			} catch {
				// fall through to the HTML page when cloning is unavailable or unauthenticated
			}
		}
	}
	try {
		const response = await fetch(parsed, {
			redirect: "follow",
			headers: { Accept: "*/*", "User-Agent": USER_AGENT },
			signal: AbortSignal.timeout(timeout),
		});
		const contentType = response.headers.get("content-type") ?? "";
		const buffer = await response.arrayBuffer();
		const rawText = new TextDecoder().decode(buffer);
		const isPdf = /application\/pdf/i.test(contentType) || /\.pdf(?:$|[?#])/i.test(parsed.href);
		const mimeType = contentType.split(";")[0]?.trim().toLowerCase() ?? "";
		const extMatch = /\.(png|jpe?g|gif|webp|bmp|svg)(?:$|[?#])/i.exec(parsed.href);
		const extMime: Record<string, string> = {
			png: "image/png",
			jpg: "image/jpeg",
			jpeg: "image/jpeg",
			gif: "image/gif",
			webp: "image/webp",
			bmp: "image/bmp",
			svg: "image/svg+xml",
		};
		const imageMime = /^image\//i.test(mimeType)
			? mimeType
			: extMatch
				? extMime[extMatch[1]!.toLowerCase()]
				: undefined;
		if (!response.ok) {
			if (mode !== "raw") {
				const scraped = await firecrawlScrape(parsed.href, timeout);
				if (scraped !== undefined) {
					const content = scraped.content.length > maxChars
						? `${scraped.content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${scraped.content.length} chars]`
						: scraped.content;
					return {
						url,
						finalUrl: response.url || url,
						status: 200,
						contentType: "text/markdown",
						title: scraped.title,
						content,
						truncated: scraped.content.length > maxChars,
					};
				}
			}
			return {
				url,
				finalUrl: response.url || url,
				status: response.status,
				contentType,
				content: rawText.slice(0, 2000),
				truncated: rawText.length > 2000,
				error: `HTTP ${response.status} ${response.statusText}`,
			};
		}
		if (imageMime !== undefined && mode !== "raw") {
			if (buffer.byteLength > 20 * 1024 * 1024) {
				return {
					url,
					finalUrl: response.url || url,
					status: response.status,
					contentType,
					content: "",
					truncated: false,
					error: `Image too large (${buffer.byteLength} bytes; max 20 MiB)`,
				};
			}
			return {
				url,
				finalUrl: response.url || url,
				status: response.status,
				contentType,
				title: undefined,
				content: `[image: ${imageMime}]`,
				truncated: false,
				image: { data: Buffer.from(buffer).toString("base64"), mimeType: imageMime },
			};
		}
		const isHtml = /text\/html|application\/xhtml/i.test(contentType) || /\<html[\s>]/i.test(rawText.slice(0, 2000));
		let content: string;
		let title: string | undefined;
		if (isPdf) {
			try {
				const extracted = await extractPdfText(buffer);
				title = extracted.title;
				content = extracted.content;
				if (extracted.truncated) content += `\n\n[truncated: extracted first ${Math.min(extracted.pages, 100)} of ${extracted.pages} pages]`;
				if (!content.trim()) content = "[PDF contained no extractable text]";
			} catch (error) {
				return {
					url,
					finalUrl: response.url || url,
					status: response.status,
					contentType,
					content: "",
					truncated: false,
					error: `PDF extraction failed: ${error instanceof Error ? error.message : String(error)}`,
				};
			}
		} else if (mode === "raw" || !isHtml) {
			content = rawText;
		} else {
			title = extractTitle(rawText);
			content = htmlToText(rawText);
		}
		if (mode !== "raw" && isHtml && content.trim().length < 100) {
			const scraped = await firecrawlScrape(parsed.href, timeout);
			if (scraped !== undefined && scraped.content.trim().length > content.trim().length) {
				content = scraped.content;
				title = scraped.title ?? title;
			}
		}
		const truncated = content.length > maxChars;
		if (truncated) content = `${content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${content.length} chars]`;
		return {
			url,
			finalUrl: response.url || url,
			status: response.status,
			contentType,
			title,
			content,
			truncated,
		};
	} catch (error) {
		if (mode !== "raw") {
			const scraped = await firecrawlScrape(parsed.href, timeout);
			if (scraped !== undefined) {
				const content = scraped.content.length > maxChars
					? `${scraped.content.slice(0, maxChars)}\n\n[truncated: showing ${maxChars} of ${scraped.content.length} chars]`
					: scraped.content;
				return {
					url,
					finalUrl: url,
					status: 200,
					contentType: "text/markdown",
					title: scraped.title,
					content,
					truncated: scraped.content.length > maxChars,
				};
			}
		}
		return {
			url,
			finalUrl: url,
			status: 0,
			contentType: "",
			content: "",
			truncated: false,
			error: error instanceof Error ? error.message : String(error),
		};
	}
}

export async function fetchPages(
	urls: string[],
	options: { mode?: "readable" | "raw"; timeoutMs?: number; maxChars?: number } = {},
): Promise<FetchedPage[]> {
	return Promise.all(urls.map((url) => fetchPage(url, options)));
}
