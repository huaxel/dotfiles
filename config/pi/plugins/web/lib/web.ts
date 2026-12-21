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
	const order = requested && requested !== "auto" ? [requested] : ["exa", "brave", "duckduckgo"];
	for (const provider of order) {
		try {
			let results: SearchResult[];
			if (provider === "exa") results = await searchExa(query, options);
			else if (provider === "brave") results = await searchBrave(query, options);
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

export interface FetchedPage {
	url: string;
	finalUrl: string;
	status: number;
	contentType: string;
	title?: string;
	content: string;
	truncated: boolean;
	error?: string;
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
	try {
		const response = await fetch(parsed, {
			redirect: "follow",
			headers: { Accept: "*/*", "User-Agent": USER_AGENT },
			signal: AbortSignal.timeout(timeout),
		});
		const contentType = response.headers.get("content-type") ?? "";
		const buffer = await response.arrayBuffer();
		const rawText = new TextDecoder().decode(buffer);
		if (!response.ok) {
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
		const isHtml = /text\/html|application\/xhtml/i.test(contentType) || /\<html[\s>]/i.test(rawText.slice(0, 2000));
		let content: string;
		let title: string | undefined;
		if (mode === "raw" || !isHtml) {
			content = rawText;
		} else {
			title = extractTitle(rawText);
			content = htmlToText(rawText);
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
