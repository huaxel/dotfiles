/**
 * Model-managed tool-result folds and subtask scopes, adapted from pi-context-bundle's projection tools
 * (labels, archive, fold stubs, unfold and scope collapse). Request-only: the stored transcript is untouched.
 */
export const ELISION_MARKER = "[context projection]";
export const ARCHIVE_ENTRIES = 48;
export const ARCHIVE_CHARS = 4_000_000;
export const UNFOLD_CHARS = 24_000;

export interface MessageLike {
	readonly role?: string;
	readonly content?: unknown;
	readonly toolCallId?: string;
	readonly toolName?: string;
}

export interface ResultRef {
	readonly id: string;
	readonly tool: string;
	readonly args: Readonly<Record<string, unknown>> | undefined;
	readonly target: string;
	readonly text: string;
}

export interface ArchivedOriginal {
	readonly id: string;
	readonly tool: string;
	readonly target: string;
	readonly tokens: number;
	readonly serial: number;
	readonly text: string;
	note?: string;
}

export function normalizeQuery(text: string): string {
	return text.replace(/[`"'\\]/g, " ").replace(/\s+/g, " ").trim().toLowerCase();
}

export function resultText(content: unknown): string {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	const parts: string[] = [];
	for (const block of content) {
		if (block && typeof block === "object" && (block as { type?: string }).type === "text") {
			parts.push(String((block as { text?: unknown }).text ?? ""));
		}
	}
	return parts.join("\n");
}

export function describeTarget(args: Readonly<Record<string, unknown>> | undefined): string {
	if (!args) return "";
	const path = args.path ?? args.file_path ?? args.url;
	if (typeof path === "string") return ` ${path}`;
	const command = args.command ?? args.query ?? args.pattern;
	if (typeof command === "string") return ` \`${command.slice(0, 120)}${command.length > 120 ? "…" : ""}\``;
	return "";
}

export function estimateTokens(text: string): number {
	return Math.max(0, Math.ceil(text.length / 4));
}

export function resultRefs(messages: readonly MessageLike[]): ResultRef[] {
	const argsById = new Map<string, Readonly<Record<string, unknown>> | undefined>();
	for (const message of messages) {
		if (!Array.isArray(message.content)) continue;
		for (const block of message.content as Array<Record<string, unknown>>) {
			if (block?.type === "toolCall" && typeof block.id === "string") {
				argsById.set(block.id, (block.arguments ?? undefined) as Readonly<Record<string, unknown>> | undefined);
			}
		}
	}
	const refs: ResultRef[] = [];
	for (const message of messages) {
		if (message.role !== "toolResult" || typeof message.toolCallId !== "string") continue;
		const args = argsById.get(message.toolCallId);
		refs.push({
			id: message.toolCallId,
			tool: typeof message.toolName === "string" ? message.toolName : "unknown",
			args,
			target: describeTarget(args).trim(),
			text: resultText(message.content),
		});
	}
	return refs;
}

export type ResultLookup =
	| { readonly kind: "one"; readonly ref: ResultRef }
	| { readonly kind: "many"; readonly refs: ResultRef[] }
	| { readonly kind: "none" };

export function resolveResult(
	target: string,
	refs: readonly ResultRef[],
	archive: ReadonlyMap<string, ArchivedOriginal>,
): ResultLookup {
	const query = target.trim();
	if (query.length === 0) return { kind: "none" };
	const serial = /^#?(\d+)$/.exec(query);
	if (serial) {
		const entry = [...archive.values()].find((item) => item.serial === Number(serial[1]));
		const ref = entry === undefined ? undefined : refs.find((item) => item.id === entry.id);
		return ref ? { kind: "one", ref } : { kind: "none" };
	}
	const exact = refs.find((item) => item.id === query);
	if (exact) return { kind: "one", ref: exact };
	const needle = normalizeQuery(query);
	if (needle.length === 0) return { kind: "none" };
	const matches = refs.filter((item) => normalizeQuery(`${item.tool} ${item.target}`).includes(needle));
	if (matches.length === 1) return { kind: "one", ref: matches[0] };
	if (matches.length > 1) return { kind: "many", refs: matches };
	return { kind: "none" };
}

export type ArchivedLookup =
	| { readonly kind: "one"; readonly entry: ArchivedOriginal }
	| { readonly kind: "many"; readonly entries: ArchivedOriginal[] }
	| { readonly kind: "none" };

export function findArchived(target: string, archive: ReadonlyMap<string, ArchivedOriginal>): ArchivedLookup {
	const query = target.trim();
	if (query.length === 0) return { kind: "none" };
	const serial = /^#?(\d+)$/.exec(query);
	if (serial) {
		const entry = [...archive.values()].find((item) => item.serial === Number(serial[1]));
		return entry ? { kind: "one", entry } : { kind: "none" };
	}
	const exact = archive.get(query);
	if (exact) return { kind: "one", entry: exact };
	const needle = normalizeQuery(query);
	if (needle.length === 0) return { kind: "none" };
	const matches = [...archive.values()].filter((item) =>
		normalizeQuery(`${item.tool} ${item.target}`).includes(needle),
	);
	if (matches.length === 1) return { kind: "one", entry: matches[0] };
	if (matches.length > 1) return { kind: "many", entries: matches };
	return { kind: "none" };
}

export function label(item: ArchivedOriginal): string {
	const target = item.target ? ` ${item.target}` : "";
	const folded = item.note !== undefined ? " [folded]" : "";
	return `#${item.serial} ${item.tool}${target} ~${item.tokens.toLocaleString("en-US")}${folded}`;
}

export function foldStub(entry: ArchivedOriginal): string {
	return `${ELISION_MARKER} folded to note: "${entry.note ?? ""}" `
		+ `(original ${entry.text.length} chars; projection_unfold #${entry.serial} restores it)`;
}

export function applyFold(message: MessageLike, entry: ArchivedOriginal): MessageLike {
	return { ...message, content: [{ type: "text", text: foldStub(entry) }] };
}

export function unfoldSlice(
	entry: ArchivedOriginal,
	cursor: string | undefined,
): { readonly text: string; readonly body: string; readonly hadNote: boolean; readonly start: number; readonly end: number } {
	const hadNote = entry.note !== undefined;
	entry.note = undefined;
	const body = entry.text;
	const parsed = Number(cursor ?? "");
	const start = Number.isInteger(parsed) && parsed > 0 && parsed < body.length ? parsed : 0;
	const end = Math.min(body.length, start + UNFOLD_CHARS);
	const header = `[projection unfold] ${label(entry)}: original ${body.length} chars, `
		+ `${entry.tokens.toLocaleString("en-US")} estimated tokens`
		+ (hadNote ? " (fold removed)" : "");
	const footer = end < body.length
		? `\n\n[chars ${start}-${end} of ${body.length}; repeat with cursor "${end}" for the rest]`
		: "";
	return { text: `${header}\n${body.slice(start, end)}${footer}`, body, hadNote, start, end };
}

export function archivePut(
	archive: Map<string, ArchivedOriginal>,
	entry: ArchivedOriginal,
	archiveState: { chars: number },
): void {
	const previous = archive.get(entry.id);
	if (previous) archiveState.chars -= previous.text.length;
	archive.delete(entry.id);
	archive.set(entry.id, entry);
	archiveState.chars += entry.text.length;
	while (archive.size > ARCHIVE_ENTRIES || archiveState.chars > ARCHIVE_CHARS) {
		const oldest = archive.keys().next();
		if (oldest.done || oldest.value === entry.id) break;
		const dropped = archive.get(oldest.value);
		archive.delete(oldest.value);
		archiveState.chars -= dropped?.text.length ?? 0;
	}
}
