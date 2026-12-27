import { arr, bool, contribute, defineFacet, int, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { webPlugin } from "./plugin.ts";
import { fetchPages, webSearch, type FetchedPage } from "./lib/web.ts";
import {
	findPassages,
	formatStoredSearchQuery,
	newResponseId,
	rememberResult,
	type StoredResult,
	type StoredSearchQuery,
} from "./lib/store.ts";
import {
	buildResearchArtifact,
	formatSourceCheckResult,
	type RecencyFilter,
} from "./lib/source-check.ts";

const ok = (text: string) => ({ output: [{ type: "text" as const, text }] });
const fail = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });

const stores = new Map<string, Map<string, StoredResult>>();
function storeFor(conversationId: string): Map<string, StoredResult> {
	let store = stores.get(conversationId);
	if (store === undefined) {
		store = new Map();
		stores.set(conversationId, store);
	}
	return store;
}

function webSearchTool() {
	return defineTool({
		name: "web_search",
		direct: true,
		description:
			"Search the web using configured Exa (primary), Brave, Firecrawl, or DuckDuckGo HTML (fallback). Pass a single query or several varied queries with `queries`. Optional provider (auto, exa, brave, firecrawl, duckduckgo), numResults (1-20, default 5), recencyFilter (day, week, month, year), domainFilter (prefix with - to exclude), and includeContent=true to fetch full readable content for the top results. Returns titles, URLs, and snippets with source citations.",
		parameters: obj({
			query: opt(str()),
			queries: opt(arr(str())),
			numResults: opt(int({ min: 1, max: 20 })),
			recencyFilter: opt(oneOf("day", "week", "month", "year")),
			domainFilter: opt(arr(str())),
			provider: opt(str()),
			includeContent: opt(bool()),
		}),
		execute: async (params, api) => {
			const queryList = params.queries?.filter((q) => q.trim()) ?? (params.query?.trim() ? [params.query.trim()] : []);
			if (queryList.length === 0) return fail("Error: No query provided. Use 'query' or 'queries' parameter.");
			const sections: string[] = [];
			const storedQueries: StoredSearchQuery[] = [];
			let hadError = false;
			for (const query of queryList) {
				try {
					const { results, provider } = await webSearch(query, {
						numResults: params.numResults,
						recencyFilter: params.recencyFilter,
						domainFilter: params.domainFilter,
						provider: params.provider,
					});
					if (results.length === 0) {
						const section = `## ${query}\n\nNo results found.`;
						sections.push(section);
						storedQueries.push({ query, provider, text: section, results: [] });
						continue;
					}
					const contentByUrl = new Map<string, string>();
					if (params.includeContent) {
						const top = results.slice(0, 3);
						const pages = await fetchPages(top.map((result) => result.url), {
							mode: "readable",
							maxChars: 12000,
						});
						for (const page of pages) {
							if (!page.error && page.content.trim()) contentByUrl.set(page.url, page.content.trim());
						}
					}
					const lines = results.map((r, i) => {
						const parts = [`### Result ${i + 1}`, `**Title:** ${r.title}`, `**URL:** ${r.url}`];
						if (r.snippet) parts.push(`\n${r.snippet}`);
						const content = contentByUrl.get(r.url);
						if (content) parts.push(`\n**Content:**\n${content}`);
						return parts.join("\n");
					});
					const section = `## ${query} (${provider})\n\n${lines.join("\n\n")}`;
					sections.push(section);
					storedQueries.push({
						query,
						provider,
						text: section,
						results: results.map((result) => ({ title: result.title, url: result.url, snippet: result.snippet })),
						...(contentByUrl.size > 0 ? { contents: Object.fromEntries(contentByUrl) } : {}),
					});
				} catch (error) {
					hadError = true;
					const message = error instanceof Error ? error.message : String(error);
					const section = `## ${query}\n\nError: ${message}`;
					sections.push(section);
					storedQueries.push({ query, text: section, results: [], error: message });
				}
			}
			const responseId = newResponseId("search");
			rememberResult(storeFor(String(api.conversationId)), responseId, { type: "search", queries: storedQueries });
			const text = `${sections.join("\n\n---\n\n")}\n\nResponse ID: ${responseId} (use get_search_content to retrieve stored query or URL content slices)`;
			return hadError && !sections.some((s) => s.includes("### Result")) ? fail(text) : ok(text);
		},
	});
}

function formatPage(page: FetchedPage): string {
	const header = [
		`## ${page.url}`,
		page.finalUrl !== page.url ? `**Final URL:** ${page.finalUrl}` : "",
		page.status ? `**Status:** ${page.status}${page.contentType ? ` (${page.contentType})` : ""}` : "",
		page.title ? `**Title:** ${page.title}` : "",
	]
		.filter(Boolean)
		.join("\n");
	if (page.error) return `${header}\n\nError: ${page.error}\n\n${page.content}`;
	return `${header}\n\n${page.content}`;
}

function fetchContentTool() {
	return defineTool({
		name: "fetch_content",
		direct: true,
		description:
			"Fetch URL(s) and extract readable text, raw textual content, PDF text, or answer a page-local question. Use mode 'readable' (default; strips HTML to readable text), 'raw' (exact textual HTTP response), or 'answer' (requires prompt; answers using only fetched content with the current model). PDFs are extracted to text (first 100 pages); direct image URLs return image content; blocked/empty pages fall back to Firecrawl when FIRECRAWL_API_KEY is set; YouTube URLs extract caption transcripts (answer mode can question the transcript); GitHub repository root URLs are cloned locally and return the path, top-level listing and README; GitHub issue and pull request URLs return the issue/PR body, comments and review comments. Supports one `url` or multiple `urls` in parallel. Appends truncation notice past maxChars (default 100000 per URL).",
		parameters: obj({
			url: opt(str()),
			urls: opt(arr(str())),
			mode: opt(oneOf("readable", "raw", "answer")),
			prompt: opt(str()),
			timeoutMs: opt(int({ min: 1000, max: 120000 })),
			maxChars: opt(int({ min: 1000, max: 500000 })),
		}),
		execute: async (params, api, context) => {
			const urlList = params.urls?.filter((u) => u.trim()) ?? (params.url?.trim() ? [params.url.trim()] : []);
			if (urlList.length === 0) return fail("Error: No URL provided.");
			const mode = params.mode === "raw" ? "raw" : "readable";
			const pages = await fetchPages(urlList, {
				mode,
				timeoutMs: params.timeoutMs,
				maxChars: params.maxChars,
			});
			const responseId = newResponseId("fetch");
			rememberResult(storeFor(String(api.conversationId)), responseId, {
				type: "fetch",
				urls: pages.map((page) => ({
					url: page.url,
					finalUrl: page.finalUrl,
					title: page.title,
					content: page.content,
					...(page.error ? { error: page.error } : {}),
				})),
			});
			const images = pages.flatMap((page) =>
				page.image ? [{ type: "image" as const, data: page.image.data, mimeType: page.image.mimeType }] : [],
			);
			if (params.mode === "answer") {
				const question = params.prompt?.trim();
				if (!question) return fail("Error: prompt is required for mode 'answer'.");
				const agent = await api.agent(context);
				if (!agent.model) return fail("Error: No active model is selected for answer mode.");
				const model = api.models.getModel(agent.model.provider, agent.model.modelId);
				if (!model) return fail(`Error: Model ${agent.model.provider}/${agent.model.modelId} is unavailable.`);
				const sections: string[] = [];
				let successes = 0;
				for (const page of pages) {
					if (page.error) {
						sections.push(formatPage(page));
						continue;
					}
					try {
						const response = await api.models.completeSimple(
							model,
							{
								systemPrompt:
									"Answer the question using only the fetched page content provided. If the content does not contain the answer, say so. Be concise and quote relevant details.",
								messages: [
									{
										role: "user",
										content:
											page.image && Array.isArray(model.input) && model.input.includes("image")
												? [
														{
															type: "text" as const,
															text: `URL: ${page.finalUrl}\n\nQuestion: ${question}\n\nContent:\n${page.content}`,
														},
														{ type: "image" as const, data: page.image.data, mimeType: page.image.mimeType },
													]
												: `URL: ${page.finalUrl}\n\nQuestion: ${question}\n\nContent:\n${page.content}`,
										timestamp: Date.now(),
									},
								],
							},
							{
								signal: context.abortSignal,
								reasoning: agent.thinkingLevel === "off" ? undefined : agent.thinkingLevel,
								sessionId: String(api.conversationId),
							},
						);
						if (response.stopReason === "error") throw new Error(response.errorMessage ?? "model error");
						const answer = response.content
							.filter((block): block is { type: "text"; text: string } => block.type === "text")
							.map((block) => block.text)
							.join("\n")
							.trim();
						const header = [
							`## ${page.url}`,
							page.finalUrl !== page.url ? `**Final URL:** ${page.finalUrl}` : "",
							page.title ? `**Title:** ${page.title}` : "",
						].filter(Boolean).join("\n");
						sections.push(`${header}\n\n**Question:** ${question}\n\n**Answer:**\n${answer || "(empty answer)"}`);
						successes += 1;
					} catch (error) {
						sections.push(`## ${page.url}\n\nAnswer failed: ${error instanceof Error ? error.message : String(error)}`);
					}
				}
				const text = `${sections.join("\n\n---\n\n")}\n\nResponse ID: ${responseId} (use get_search_content to retrieve stored URL content slices)`;
				return { output: [...images, { type: "text" as const, text }], ...(successes === 0 ? { isError: true } : {}) };
			}
			const text = `${pages.map(formatPage).join("\n\n---\n\n")}\n\nResponse ID: ${responseId} (use get_search_content to retrieve stored URL content slices)`;
			const successes = pages.filter((p) => !p.error).length;
			return { output: [...images, { type: "text" as const, text }], ...(successes === 0 ? { isError: true } : {}) };
		},
	});
}



function sourceCheckTool() {
	return defineTool({
		name: "source_check",
		direct: true,
		description:
			"Check a claim against web sources and return a bounded machine-readable research artifact with exact passage citations. Optional queries (default: the claim), numResults (1-20, default 5), fetchContent (fetch up to 5 result pages for passage extraction), recencyFilter (day, week, month, year), domainFilter (prefix with - to exclude), and provider.",
		parameters: obj({
			claim: str(),
			queries: opt(arr(str())),
			numResults: opt(int({ min: 1, max: 20 })),
			fetchContent: opt(bool()),
			recencyFilter: opt(oneOf("day", "week", "month", "year")),
			domainFilter: opt(arr(str())),
			provider: opt(str()),
		}),
		execute: async (params, api) => {
			const claim = params.claim.trim();
			if (!claim) return fail("Error: 'claim' is required.");
			const requestedQueries = params.queries?.map((query) => query.trim()).filter(Boolean) ?? [];
			const queries = (requestedQueries.length > 0 ? requestedQueries : [claim]).slice(0, 8);
			const numResults = params.numResults ?? 5;
			const resultsByUrl = new Map<string, { title: string; url: string; snippet: string }>();
			const errors: Array<{ query: string; error: string }> = [];
			let providerName: string | undefined;
			for (const query of queries) {
				try {
					const response = await webSearch(query, {
						numResults,
						recencyFilter: params.recencyFilter,
						domainFilter: params.domainFilter,
						provider: params.provider,
					});
					providerName ??= response.provider;
					for (const result of response.results) {
						if (!resultsByUrl.has(result.url)) resultsByUrl.set(result.url, result);
					}
				} catch (error) {
					errors.push({ query, error: error instanceof Error ? error.message : String(error) });
				}
			}
			const results = [...resultsByUrl.values()].slice(0, 20);
			let fetched: FetchedPage[] = [];
			if (params.fetchContent && results.length > 0) {
				const urls = results.slice(0, 5).map((result) => result.url);
				try {
					fetched = await fetchPages(urls, { mode: "readable", maxChars: 60000 });
				} catch (error) {
					const message = error instanceof Error ? error.message : String(error);
					fetched = urls.map((url) => ({ url, finalUrl: url, status: 0, contentType: "", content: "", truncated: false, error: message }));
				}
			}
			const responseId = newResponseId("research");
			const artifact = buildResearchArtifact({
				id: responseId,
				query: claim,
				provider: providerName,
				results,
				fetched,
				recency: params.recencyFilter as RecencyFilter | undefined,
				domainFilter: params.domainFilter,
				errors,
			});
			rememberResult(storeFor(String(api.conversationId)), responseId, {
				type: "research",
				artifact,
				text: JSON.stringify(artifact, null, 2),
			});
			return ok(formatSourceCheckResult(artifact));
		},
	});
}

function getSearchContentTool() {
	return defineTool({
		name: "get_search_content",
		description:
			"Retrieve bounded content slices or find matching passages from a previous web_search or fetch_content response. Requires responseId from that result. Select query/queryIndex for search text, or url/urlIndex for stored URL content; supports offset/limit paging and findText (exact, case-insensitive, fuzzy).",
		direct: true,
		parameters: obj({
			responseId: str(),
			query: opt(str()),
			queryIndex: opt(int({ min: 0 })),
			url: opt(str()),
			urlIndex: opt(int({ min: 0 })),
			offset: opt(int({ min: 0 })),
			limit: opt(int({ min: 1, max: 100000 })),
			findText: opt(str()),
			findMode: opt(oneOf("exact", "case-insensitive", "fuzzy")),
		}),
		execute: async (params, api) => {
			const data = storeFor(String(api.conversationId)).get(params.responseId);
			if (!data) return fail(`Error: No stored results for responseId ${params.responseId}. Use a responseId returned by web_search or fetch_content.`);
			let content: string | undefined;
			let label = "";
			let available = "";
			if (data.type === "research") {
				content = data.text;
				label = "research artifact";
			} else if (data.type === "fetch") {
				available = data.urls.map((u, i) => `${i}: ${u.url}`).join("\n") || "none";
				let index = params.urlIndex;
				if (params.url !== undefined) index = data.urls.findIndex((u) => u.url === params.url || u.finalUrl === params.url);
				if (index === undefined) index = data.urls.length === 1 ? 0 : undefined;
				if (index === undefined) return fail(`Specify url or urlIndex for responseId ${params.responseId}. Available URLs:\n${available}`);
				const target = data.urls[index];
				if (!target) return fail(`URL index ${index} is out of range for responseId ${params.responseId}. Available URLs:\n${available}`);
				content = target.content || (target.error ? `Error: ${target.error}` : "");
				label = target.url;
			} else {
				available = data.queries.map((q, i) => `${i}: ${q.query}`).join("\n") || "none";
				let queryIndex = params.queryIndex;
				if (params.query !== undefined) {
					queryIndex = data.queries.findIndex((q) => q.query.toLowerCase() === params.query!.toLowerCase());
					if (queryIndex < 0) queryIndex = data.queries.findIndex((q) => q.query.toLowerCase().includes(params.query!.toLowerCase()));
				}
				if (queryIndex !== undefined) {
					const q = data.queries[queryIndex];
					if (!q) return fail(`Query index ${queryIndex} is out of range for responseId ${params.responseId}. Available queries:\n${available}`);
					label = `query: ${q.query}`;
					if (params.url !== undefined || params.urlIndex !== undefined) {
						const urls = q.results.map((r) => r.url);
						let urlIndex = params.urlIndex;
						if (params.url !== undefined) urlIndex = urls.findIndex((u) => u === params.url);
						if (urlIndex === undefined) return fail(`Specify url or urlIndex. Available URLs:\n${urls.map((u, i) => `${i}: ${u}`).join("\n") || "none"}`);
						const url = urls[urlIndex];
						if (!url) return fail(`URL index ${urlIndex} is out of range. Available URLs:\n${urls.map((u, i) => `${i}: ${u}`).join("\n") || "none"}`);
						content = q.contents?.[url] ?? "";
						if (!content) return fail(`No stored content for URL ${url} in query "${q.query}". Use urlIndex with includeContent results or fetch_content.`);
						label = `query: ${q.query} url: ${url}`;
					} else {
						content = formatStoredSearchQuery(q);
					}
				} else if (params.url !== undefined || params.urlIndex !== undefined) {
					const all = data.queries.flatMap((q) => q.results.map((r) => ({ query: q, url: r.url, content: q.contents?.[r.url] })));
					let item = params.url !== undefined ? all.find((entry) => entry.url === params.url) : all[params.urlIndex ?? 0];
					if (!item || !item.content) return fail(`No stored URL content matched. Available URLs:\n${all.map((entry, i) => `${i}: ${entry.url}`).join("\n") || "none"}`);
					content = item.content;
					label = `query: ${item.query.query} url: ${item.url}`;
				} else {
					return fail(`Specify query/queryIndex or url/urlIndex for responseId ${params.responseId}. Available queries:\n${available}`);
				}
			}
			content = content ?? "";
			if (params.findText !== undefined && params.findText.trim()) {
				const matches = findPassages(content, params.findText, params.findMode ?? "case-insensitive");
				if (matches.length === 0) return fail(`Unable to find ${JSON.stringify(params.findText)} in ${label} for responseId ${params.responseId}. Try another query/url or fetch_content for current content.`);
				return ok(`[get_search_content ${params.responseId}] ${label}\n\n${matches.map((match) => `[offset ${match.offset}]\n${match.excerpt}`).join("\n\n---\n\n")}`);
			}
			const offset = params.offset ?? 0;
			const limit = params.limit ?? 20000;
			if (offset > content.length) return fail(`Offset ${offset} is out of range for ${label} (length ${content.length}).`);
			const slice = content.slice(offset, offset + limit);
			const next = offset + slice.length < content.length ? `\n\n[next offset: ${offset + slice.length}]` : "";
			return ok(`[get_search_content ${params.responseId}] ${label} (${offset}-${offset + slice.length} of ${content.length} chars)\n\n${slice}${next}`);
		},
	});
}

export default defineFacet((host) => {
	contribute(host, webPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: webPlugin.id("agent"),
				tools: [webSearchTool(), fetchContentTool(), getSearchContentTool(), sourceCheckTool()],
			}),
		]);
	});
});
