import fs from "node:fs";
import { arr, bool, contribute, defineFacet, int, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension, section } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { memoryPlugin } from "./plugin.ts";
import {
	buildMemoryContext,
	buildPreview,
	checkCollection,
	clampSearchLimit,
	dailyPath,
	detectQmd,
	ensureDirs,
	ensureQmdEmbed,
	formatPreviewBlock,
	forgetBlocks,
	getMemoryInventory,
	getQmdResultPath,
	getQmdResultText,
	isValidDailyDate,
	memoryDir,
	memoryPaths,
	nowTimestamp,
	parseScratchpad,
	readFileSafe,
	readRecoveryRecord,
	recoveryFilePath,
	runQmdSearch,
	scheduleQmdUpdate,
	scratchpadAdd,
	scratchpadClearDone,
	scratchpadToggle,
	serializeScratchpad,
	setupQmdCollection,
	todayStr,
	qmdInstallInstructions,
	writeRecoveryRecord,
	type MemoryTarget,
} from "./memory.ts";

const ok = (text: string) => ({ output: [{ type: "text" as const, text }] });
const fail = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });

function shortSessionId(id: string): string {
	return String(id).slice(0, 8);
}
function memoryFilePath(target: "long_term" | "scratchpad"): string {
	const paths = memoryPaths();
	return target === "long_term" ? paths.longTerm : paths.scratchpad;
}

function memoryWriteTool() {
	return defineTool({
		name: "memory_write",
		direct: true,
		description:
			"Write to memory files. Two targets: 'long_term' writes to MEMORY.md (curated durable facts, decisions, preferences), mode 'append' or 'overwrite'; 'daily' appends to today's daily log (daily/<YYYY-MM-DD>.md). Use when the user asks you to remember something, or when you learn important preferences/decisions. Use #tags (e.g. #decision, #preference, #lesson, #bug) and [[links]] to improve searchability.",
		parameters: obj({
			target: oneOf("long_term", "daily"),
			content: str({ description: "Content to write (Markdown)" }),
			mode: opt(oneOf("append", "overwrite")),
		}),
		execute: async (params, api) => {
			ensureDirs();
			const { target, content } = params;
			const mode = params.mode ?? "append";
			const sid = shortSessionId(api.conversationId);
			const ts = nowTimestamp();
			const paths = memoryPaths();
			if (target === "daily") {
				const filePath = dailyPath(todayStr());
				const existing = readFileSafe(filePath) ?? "";
				const separator = existing.trim() ? "\n\n" : "";
				fs.writeFileSync(filePath, `${existing}${separator}<!-- ${ts} [${sid}] -->\n${content}`, "utf-8");
				scheduleQmdUpdate();
				return ok(`Appended to daily log: ${filePath}\n\n${formatPreviewBlock("Existing daily log preview", existing, "end")}`);
			}
			const existing = readFileSafe(paths.longTerm) ?? "";
			if (mode === "overwrite") {
				fs.writeFileSync(paths.longTerm, `<!-- last updated: ${ts} [${sid}] -->\n${content}`, "utf-8");
				scheduleQmdUpdate();
				return ok(`Overwrote MEMORY.md\n\n${formatPreviewBlock("Existing MEMORY.md preview", existing, "middle")}`);
			}
			const separator = existing.trim() ? "\n\n" : "";
			fs.writeFileSync(paths.longTerm, `${existing}${separator}<!-- ${ts} [${sid}] -->\n${content}`, "utf-8");
			scheduleQmdUpdate();
			return ok(`Appended to MEMORY.md\n\n${formatPreviewBlock("Existing MEMORY.md preview", existing, "middle")}`);
		},
	});
}

function scratchpadTool() {
	return defineTool({
		name: "scratchpad",
		direct: true,
		description:
			"Manage a checklist of things to fix later or keep in mind. Actions: 'add' adds an unchecked item (- [ ] text); 'done' marks an item done (- [x] text), matching by substring; 'undo' unchecks a done item; 'clear_done' removes all checked items; 'list' shows all items.",
		parameters: obj({
			action: oneOf("add", "done", "undo", "clear_done", "list"),
			text: opt(str()),
		}),
		execute: async (params, api) => {
			ensureDirs();
			const { action, text } = params;
			const sid = shortSessionId(api.conversationId);
			const ts = nowTimestamp();
			const paths = memoryPaths();
			const existing = readFileSafe(paths.scratchpad) ?? "";
			const items = parseScratchpad(existing);
			if (action === "list") {
				if (items.length === 0) return ok("Scratchpad is empty.");
				return ok(formatPreviewBlock("Scratchpad preview", serializeScratchpad(items), "start"));
			}
			if (action === "add") {
				if (!text) return fail("Error: 'text' is required for add.");
				const serialized = scratchpadAdd(existing, text, `<!-- ${ts} [${sid}] -->`);
				fs.writeFileSync(paths.scratchpad, serialized, "utf-8");
				scheduleQmdUpdate();
				return ok(`Added: - [ ] ${text}\n\n${formatPreviewBlock("Scratchpad preview", serialized, "start")}`);
			}
			if (action === "done" || action === "undo") {
				if (!text) return fail(`Error: 'text' is required for ${action}.`);
				const targetDone = action === "done";
				const toggled = scratchpadToggle(existing, text, targetDone);
				if (!toggled.matched) {
					return fail(`No matching ${targetDone ? "open" : "done"} item found for: "${text}"`);
				}
				fs.writeFileSync(paths.scratchpad, toggled.content, "utf-8");
				scheduleQmdUpdate();
				return ok(`Updated.\n\n${formatPreviewBlock("Scratchpad preview", toggled.content, "start")}`);
			}
			if (action === "clear_done") {
				const cleared = scratchpadClearDone(existing);
				fs.writeFileSync(paths.scratchpad, cleared.content, "utf-8");
				scheduleQmdUpdate();
				return ok(`Cleared ${cleared.removed} done item(s).\n\n${formatPreviewBlock("Scratchpad preview", cleared.content, "start")}`);
			}
			return fail(`Unknown action: ${action}`);
		},
	});
}

function memoryReadTool() {
	return defineTool({
		name: "memory_read",
		direct: true,
		description:
			"Read a memory file. Targets: 'long_term' (MEMORY.md), 'scratchpad' (SCRATCHPAD.md), 'daily' (specific day's log; default today; date YYYY-MM-DD), 'list' (list all daily log files).",
		parameters: obj({
			target: oneOf("long_term", "scratchpad", "daily", "list"),
			date: opt(str()),
		}),
		execute: async (params) => {
			ensureDirs();
			const { target, date } = params;
			if (target === "list") {
				try {
					const files = fs.readdirSync(memoryPaths().daily).filter((f) => f.endsWith(".md")).sort().reverse();
					if (files.length === 0) return ok("No daily logs found.");
					return ok(`Daily logs:\n${files.map((f) => `- ${f}`).join("\n")}`);
				} catch {
					return ok("No daily logs directory.");
				}
			}
			if (target === "daily") {
				const d = date ?? todayStr();
				if (!isValidDailyDate(d)) return fail(`Invalid date format: ${d}. Use YYYY-MM-DD.`);
				const filePath = dailyPath(d);
				const content = readFileSafe(filePath);
				if (!content) return ok(`No daily log for ${d}.`);
				return ok(content);
			}
			if (target === "scratchpad") {
				const content = readFileSafe(memoryFilePath("scratchpad"));
				return ok(content?.trim() ? content : "SCRATCHPAD.md is empty or does not exist.");
			}
			const content = readFileSafe(memoryFilePath("long_term"));
			return ok(content ? content : "MEMORY.md is empty or does not exist.");
		},
	});
}

function memoryForgetTool() {
	return defineTool({
		name: "memory_forget",
		direct: true,
		description:
			"Delete outdated or incorrect facts from memory. Removes every entry/paragraph containing the match string (case-insensitive substring) from MEMORY.md, or from a daily log when target='daily'. Every deletion creates a durable recovery record whose visible recovery ID can be passed to memory_restore if the deletion was wrong. Use when the user corrects a stored fact or a memory is no longer true.",
		parameters: obj({
			match: str(),
			target: opt(oneOf("long_term", "daily")),
			date: opt(str()),
		}),
		execute: async (params) => {
			ensureDirs();
			const target: MemoryTarget = params.target ?? "long_term";
			if (!params.match.trim()) return fail("Error: 'match' must not be empty.");
			let filePath: string;
			let recoveryDate: string | undefined;
			if (target === "daily") {
				const d = params.date ?? todayStr();
				if (!isValidDailyDate(d)) return fail(`Invalid date format: ${d}. Use YYYY-MM-DD.`);
				filePath = dailyPath(d);
				recoveryDate = d;
			} else filePath = memoryPaths().longTerm;
			const existing = readFileSafe(filePath);
			if (!existing?.trim()) return ok(`Nothing stored in ${filePath} — nothing to forget.`);
			const result = forgetBlocks(existing, params.match);
			if (result.removed.length === 0) return ok(`No entries matching "${params.match}" in ${filePath}.`);
			const recovery = writeRecoveryRecord(target, recoveryDate, result.removed);
			fs.writeFileSync(filePath, result.content, "utf-8");
			scheduleQmdUpdate();
			const removedPreview = buildPreview(result.removed.join("\n\n"), {
				maxLines: 120,
				maxChars: 4000,
				mode: "start",
			});
			return ok(
				`Removed ${result.removed.length} entr${result.removed.length === 1 ? "y" : "ies"} from ${filePath}. ` +
					`Recovery ID: ${recovery.id}. To undo this deletion, call memory_restore with that ID.\n\n` +
					`Removed content preview:\n\n${removedPreview.preview}`,
			);
		},
	});
}

function memoryRestoreTool() {
	return defineTool({
		name: "memory_restore",
		direct: true,
		description:
			"Restore entries removed by memory_forget using the recovery ID returned by that tool. Restoration is idempotent and appends only missing entries, so later memory writes survive.",
		parameters: obj({ recoveryId: str() }),
		execute: async (params) => {
			ensureDirs();
			const loaded = readRecoveryRecord(params.recoveryId);
			if (!loaded) return fail(`No valid recovery record found for ID ${params.recoveryId}.`);
			const { record, filePath: recordPath } = loaded;
			if (record.restoredAt) return ok(`Recovery ${record.id} was already restored at ${record.restoredAt}.`);
			const targetPath = record.target === "daily" ? dailyPath(record.date as string) : memoryPaths().longTerm;
			const existing = readFileSafe(targetPath) ?? "";
			const missingEntries = record.removedContent.filter((entry) => !existing.includes(entry));
			if (missingEntries.length > 0) {
				const separator = existing.trim() ? "\n\n" : "";
				fs.writeFileSync(targetPath, `${existing}${separator}${missingEntries.join("\n\n")}\n`, "utf-8");
				scheduleQmdUpdate();
			}
			record.restoredAt = new Date().toISOString();
			fs.writeFileSync(recordPath, `${JSON.stringify(record, null, 2)}\n`, "utf-8");
			return ok(
				missingEntries.length > 0
					? `Restored ${missingEntries.length} entr${missingEntries.length === 1 ? "y" : "ies"} to ${targetPath}.`
					: `Recovery ${record.id} was already present in ${targetPath}; marked as restored.`,
			);
		},
	});
}

function memorySearchTool() {
	return defineTool({
		name: "memory_search",
		direct: true,
		description:
			"Search across all memory files (MEMORY.md, SCRATCHPAD.md, daily logs). Modes: 'keyword' (default, fast BM25; best for specific terms, dates, names, #tags, [[links]]), 'semantic' (meaning-based), 'deep' (hybrid + reranking). Uses qmd.",
		parameters: obj({
			query: str(),
			mode: opt(oneOf("keyword", "semantic", "deep")),
			limit: opt(int({ min: 1 })),
		}),
		execute: async (params) => {
			if (!(await detectQmd())) return fail(qmdInstallInstructions());
			let hasCollection = await checkCollection("pi-memory");
			if (!hasCollection) hasCollection = await setupQmdCollection();
			if (!hasCollection) return fail("Could not set up qmd pi-memory collection. Check that qmd is working and the memory directory exists.");
			const mode = params.mode ?? "keyword";
			const limit = clampSearchLimit(params.limit);
			try {
				const { results, stderr } = await runQmdSearch(mode, params.query, limit);
				const needsEmbed = /need embeddings/i.test(stderr);
				const embedStarted = needsEmbed ? ensureQmdEmbed() : false;
				if (results.length === 0) {
					if (needsEmbed && (mode === "semantic" || mode === "deep")) {
						return ok(
							[
								`No results found for "${params.query}" (mode: ${mode}).`,
								"",
								"qmd reports missing vector embeddings for one or more documents.",
								...(embedStarted
									? ["Embedding has been started in the background — retry shortly."]
									: ["Run this once, then retry:", "  qmd embed"]),
							].join("\n"),
						);
					}
					return ok(`No results found for "${params.query}" (mode: ${mode}).`);
				}
				const formatted = results
					.map((r, i) => {
						const parts: string[] = [`### Result ${i + 1}`];
						const filePath = getQmdResultPath(r);
						if (filePath) parts.push(`**File:** ${filePath}`);
						if (r.score != null) parts.push(`**Score:** ${r.score}`);
						const text = getQmdResultText(r);
						if (text) parts.push(`\n${text}`);
						return parts.join("\n");
					})
					.join("\n\n---\n\n");
				return ok(formatted);
			} catch (error) {
				return fail(`memory_search error: ${error instanceof Error ? error.message : String(error)}`);
			}
		},
	});
}

function memoryStatusTool() {
	return defineTool({
		name: "memory_status",
		direct: true,
		description:
			"Report the health of the memory system: where files live, what's stored, whether qmd search is available, whether the pi-memory collection exists, and active configuration. Use when search behaves unexpectedly or to confirm setup.",
		parameters: obj({}),
		execute: async () => {
			ensureDirs();
			const inv = getMemoryInventory();
			const qmdOk = await detectQmd();
			let collectionOk = false;
			if (qmdOk) collectionOk = await checkCollection("pi-memory");
			const mark = (ok: boolean) => (ok ? "✓" : "✗");
			const lines = [
				"# Memory status",
				"",
				`- Memory dir: ${inv.dir}`,
				`- MEMORY.md: ${inv.longTermChars} chars`,
				`- Scratchpad: ${inv.scratchpadOpen} open / ${inv.scratchpadTotal} total`,
				`- Daily logs: ${inv.dailyCount}${inv.latestDaily ? ` (latest ${inv.latestDaily})` : ""}`,
				"",
				"## Search (qmd)",
				`- qmd available: ${mark(qmdOk)}`,
				...(qmdOk ? [`- Collection pi-memory: ${mark(collectionOk)}`] : ["", qmdInstallInstructions()]),
				"",
				"## Configuration",
				`- PI_MEMORY_DIR: ${process.env.PI_MEMORY_DIR ? "set" : "default"}`,
				`- PI_MEMORY_QMD_UPDATE: ${process.env.PI_MEMORY_QMD_UPDATE ?? "background"}`,
			];
			return ok(lines.join("\n"));
		},
	});
}

let cachedContext: { date: string; text: string } | undefined;
function memorySectionText(): string | undefined {
	const date = todayStr();
	if (!cachedContext || cachedContext.date !== date) {
		cachedContext = { date, text: buildMemoryContext("") };
	}
	return cachedContext.text || undefined;
}
export function invalidateMemoryContext(): void {
	cachedContext = undefined;
}

export default defineFacet((host) => {
	contribute(host, memoryPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: memoryPlugin.id("agent"),
				tools: [
					memoryWriteTool(),
					scratchpadTool(),
					memoryReadTool(),
					memoryForgetTool(),
					memoryRestoreTool(),
					memorySearchTool(),
					memoryStatusTool(),
				],
				sections: [section("memory", () => memorySectionText())],
			}),
		]);
	});
});
