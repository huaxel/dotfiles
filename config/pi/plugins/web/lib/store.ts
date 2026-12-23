export interface StoredSearchResult {
	readonly title: string;
	readonly url: string;
	readonly snippet: string;
}

export interface StoredSearchQuery {
	readonly query: string;
	readonly provider?: string;
	readonly text: string;
	readonly results: readonly StoredSearchResult[];
	readonly contents?: Readonly<Record<string, string>>;
	readonly error?: string;
}

export interface StoredFetchUrl {
	readonly url: string;
	readonly finalUrl?: string;
	readonly title?: string;
	readonly content: string;
	readonly error?: string;
}

export type StoredResult =
	| { readonly type: "search"; readonly queries: readonly StoredSearchQuery[] }
	| { readonly type: "fetch"; readonly urls: readonly StoredFetchUrl[] }
	| { readonly type: "research"; readonly artifact: unknown; readonly text: string };

const MAX_STORED_RESULTS = 50;

export function newResponseId(prefix: string): string {
	return `${prefix}-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;
}

export function rememberResult(store: Map<string, StoredResult>, id: string, result: StoredResult): void {
	store.set(id, result);
	while (store.size > MAX_STORED_RESULTS) {
		const oldest = store.keys().next().value;
		if (oldest === undefined) break;
		store.delete(oldest);
	}
}

export function formatStoredSearchQuery(query: StoredSearchQuery): string {
	if (query.error) return `## ${query.query}\n\nError: ${query.error}`;
	if (query.results.length === 0) return `## ${query.query}\n\nNo results found.`;
	const blocks = query.results.map((result, index) => {
		const lines = [`### Result ${index + 1}`, `**Title:** ${result.title}`, `**URL:** ${result.url}`];
		if (result.snippet) lines.push(`\n${result.snippet}`);
		const content = query.contents?.[result.url];
		if (content) lines.push(`\n**Content:**\n${content}`);
		return lines.join("\n");
	});
	return `## ${query.query}${query.provider ? ` (${query.provider})` : ""}\n\n${blocks.join("\n\n")}`;
}

export function findPassages(
	content: string,
	findText: string,
	findMode: "exact" | "case-insensitive" | "fuzzy" = "case-insensitive",
	maxMatches = 10,
): Array<{ offset: number; excerpt: string }> {
	const needle = findText.trim();
	if (!needle) return [];
	const haystack = findMode === "exact" ? content : content.toLowerCase();
	const search = findMode === "exact" ? needle : needle.toLowerCase();
	if (findMode === "fuzzy") {
		// Fall back to case-insensitive substring matching for broad compatibility.
		const target = needle.toLowerCase();
		const matches: Array<{ offset: number; excerpt: string }> = [];
		let from = 0;
		while (matches.length < maxMatches) {
			const index = haystack.indexOf(target, from);
			if (index < 0) break;
			const start = Math.max(0, index - 100);
			const end = Math.min(content.length, index + target.length + 500);
			matches.push({ offset: index, excerpt: content.slice(start, end).trim() });
			from = index + target.length;
		}
		return matches;
	}
	const matches: Array<{ offset: number; excerpt: string }> = [];
	let from = 0;
	while (matches.length < maxMatches) {
		const index = haystack.indexOf(search, from);
		if (index < 0) break;
		const start = Math.max(0, index - 100);
		const end = Math.min(content.length, index + search.length + 500);
		matches.push({ offset: index, excerpt: content.slice(start, end).trim() });
		from = index + Math.max(1, search.length);
	}
	return matches;
}
