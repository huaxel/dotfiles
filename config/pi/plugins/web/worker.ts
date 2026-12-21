import { arr, bool, contribute, defineFacet, int, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { webPlugin } from "./plugin.ts";
import { fetchPages, webSearch, type FetchedPage } from "./lib/web.ts";

const ok = (text: string) => ({ output: [{ type: "text" as const, text }] });
const fail = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });

function webSearchTool() {
	return defineTool({
		name: "web_search",
		direct: true,
		description:
			"Search the web using configured Exa (primary), Brave (fallback), or DuckDuckGo HTML. Pass a single query or several varied queries with `queries`. Optional provider (auto, exa, brave, duckduckgo), numResults (1-20, default 5), recencyFilter (day, week, month, year), and domainFilter (prefix with - to exclude). Returns titles, URLs, and snippets with source citations.",
		parameters: obj({
			query: opt(str()),
			queries: opt(arr(str())),
			numResults: opt(int({ min: 1, max: 20 })),
			recencyFilter: opt(oneOf("day", "week", "month", "year")),
			domainFilter: opt(arr(str())),
			provider: opt(str()),
		}),
		execute: async (params) => {
			const queryList = params.queries?.filter((q) => q.trim()) ?? (params.query?.trim() ? [params.query.trim()] : []);
			if (queryList.length === 0) return fail("Error: No query provided. Use 'query' or 'queries' parameter.");
			const sections: string[] = [];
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
						sections.push(`## ${query}\n\nNo results found.`);
						continue;
					}
					const lines = results.map((r, i) => {
						const parts = [`### Result ${i + 1}`, `**Title:** ${r.title}`, `**URL:** ${r.url}`];
						if (r.snippet) parts.push(`\n${r.snippet}`);
						return parts.join("\n");
					});
					sections.push(`## ${query} (${provider})\n\n${lines.join("\n\n")}`);
				} catch (error) {
					hadError = true;
					sections.push(`## ${query}\n\nError: ${error instanceof Error ? error.message : String(error)}`);
				}
			}
			const text = sections.join("\n\n---\n\n");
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
			"Fetch URL(s) and extract readable text or raw textual content. Use mode 'readable' (default; strips HTML to readable text) or 'raw' (exact textual HTTP response). Supports one `url` or multiple `urls` in parallel. Appends truncation notice past maxChars (default 100000 per URL).",
		parameters: obj({
			url: opt(str()),
			urls: opt(arr(str())),
			mode: opt(oneOf("readable", "raw")),
			timeoutMs: opt(int({ min: 1000, max: 120000 })),
			maxChars: opt(int({ min: 1000, max: 500000 })),
		}),
		execute: async (params) => {
			const urlList = params.urls?.filter((u) => u.trim()) ?? (params.url?.trim() ? [params.url.trim()] : []);
			if (urlList.length === 0) return fail("Error: No URL provided.");
			const pages = await fetchPages(urlList, {
				mode: params.mode,
				timeoutMs: params.timeoutMs,
				maxChars: params.maxChars,
			});
			const text = pages.map(formatPage).join("\n\n---\n\n");
			const successes = pages.filter((p) => !p.error).length;
			return successes === 0 ? fail(text) : ok(text);
		},
	});
}

export default defineFacet((host) => {
	contribute(host, webPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: webPlugin.id("agent"),
				tools: [webSearchTool(), fetchContentTool()],
			}),
		]);
	});
});
