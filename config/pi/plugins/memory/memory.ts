import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";

const runExec = promisify(execFile);

export function memoryDir(): string {
	return process.env.PI_MEMORY_DIR || path.join(process.env.HOME ?? os.homedir(), ".pi", "agent", "memory");
}
const memoryFile = () => path.join(memoryDir(), "MEMORY.md");
const scratchpadFile = () => path.join(memoryDir(), "SCRATCHPAD.md");
const dailyDir = () => path.join(memoryDir(), "daily");
const recoveryDir = () => path.join(memoryDir(), "recovery");

export function ensureDirs(): void {
	fs.mkdirSync(memoryDir(), { recursive: true });
	fs.mkdirSync(dailyDir(), { recursive: true });
	fs.mkdirSync(recoveryDir(), { recursive: true });
}

function pad2(n: number): string {
	return String(n).padStart(2, "0");
}
export function localDateStr(d: Date): string {
	return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}
export function todayStr(): string {
	return localDateStr(new Date());
}
export function yesterdayStr(): string {
	const d = new Date();
	d.setDate(d.getDate() - 1);
	return localDateStr(d);
}
export function nowTimestamp(): string {
	const d = new Date();
	return `${localDateStr(d)} ${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
}
export function readFileSafe(filePath: string): string | null {
	try {
		return fs.readFileSync(filePath, "utf-8");
	} catch {
		return null;
	}
}
const DAILY_DATE_REGEX = /^\d{4}-\d{2}-\d{2}$/;
export function isValidDailyDate(date: string): boolean {
	if (!DAILY_DATE_REGEX.test(date)) return false;
	const [year, month, day] = date.split("-").map(Number);
	const parsed = new Date(Date.UTC(year, month - 1, day));
	return parsed.getUTCFullYear() === year && parsed.getUTCMonth() === month - 1 && parsed.getUTCDate() === day;
}
export function dailyPath(date: string): string {
	if (!isValidDailyDate(date)) throw new Error(`Invalid daily date: ${date}. Expected YYYY-MM-DD.`);
	return path.join(dailyDir(), `${date}.md`);
}

const RESPONSE_PREVIEW_MAX_CHARS = 4_000;
const RESPONSE_PREVIEW_MAX_LINES = 120;
const CONTEXT_LONG_TERM_MAX_CHARS = 4_000;
const CONTEXT_LONG_TERM_MAX_LINES = 150;
const CONTEXT_SCRATCHPAD_MAX_CHARS = 2_000;
const CONTEXT_SCRATCHPAD_MAX_LINES = 120;
const CONTEXT_DAILY_MAX_CHARS = 3_000;
const CONTEXT_DAILY_MAX_LINES = 120;
const CONTEXT_MAX_CHARS = 16_000;

type TruncateMode = "start" | "end" | "middle";
interface PreviewResult {
	preview: string;
	truncated: boolean;
	totalLines: number;
	totalChars: number;
	previewLines: number;
	previewChars: number;
}
function normalizeContent(content: string): string {
	return content.trim();
}
function truncateLines(lines: string[], maxLines: number, mode: TruncateMode) {
	if (maxLines <= 0 || lines.length <= maxLines) return { lines, truncated: false };
	if (mode === "end") return { lines: lines.slice(-maxLines), truncated: true };
	if (mode === "middle" && maxLines > 1) {
		const marker = "... (truncated) ...";
		const keep = maxLines - 1;
		const headCount = Math.ceil(keep / 2);
		const tailCount = Math.floor(keep / 2);
		return {
			lines: [...lines.slice(0, headCount), marker, ...(tailCount > 0 ? lines.slice(-tailCount) : [])],
			truncated: true,
		};
	}
	return { lines: lines.slice(0, maxLines), truncated: true };
}
function truncateText(text: string, maxChars: number, mode: TruncateMode) {
	if (maxChars <= 0 || text.length <= maxChars) return { text, truncated: false };
	if (mode === "end") return { text: text.slice(-maxChars), truncated: true };
	if (mode === "middle" && maxChars > 10) {
		const marker = "... (truncated) ...";
		const keep = maxChars - marker.length;
		if (keep > 0) {
			const headCount = Math.ceil(keep / 2);
			const tailCount = Math.floor(keep / 2);
			return {
				text: text.slice(0, headCount) + marker + text.slice(text.length - tailCount),
				truncated: true,
			};
		}
	}
	return { text: text.slice(0, maxChars), truncated: true };
}
export function buildPreview(
	content: string,
	options: { maxLines: number; maxChars: number; mode: TruncateMode },
): PreviewResult {
	const normalized = normalizeContent(content);
	if (!normalized)
		return { preview: "", truncated: false, totalLines: 0, totalChars: 0, previewLines: 0, previewChars: 0 };
	const lines = normalized.split("\n");
	const totalLines = lines.length;
	const totalChars = normalized.length;
	const lineResult = truncateLines(lines, options.maxLines, options.mode);
	const text = lineResult.lines.join("\n");
	const charResult = truncateText(text, options.maxChars, options.mode);
	const preview = charResult.text;
	return {
		preview,
		truncated: lineResult.truncated || charResult.truncated,
		totalLines,
		totalChars,
		previewLines: preview ? preview.split("\n").length : 0,
		previewChars: preview.length,
	};
}
export function formatPreviewBlock(label: string, content: string, mode: TruncateMode): string {
	const result = buildPreview(content, {
		maxLines: RESPONSE_PREVIEW_MAX_LINES,
		maxChars: RESPONSE_PREVIEW_MAX_CHARS,
		mode,
	});
	if (!result.preview) return `${label}: empty.`;
	const meta = `${label} (${result.totalLines} lines, ${result.totalChars} chars)`;
	const note = result.truncated
		? `\n[preview truncated: showing ${result.previewLines}/${result.totalLines} lines, ${result.previewChars}/${result.totalChars} chars]`
		: "";
	return `${meta}\n\n${result.preview}${note}`;
}
function formatContextSection(
	label: string,
	content: string,
	mode: TruncateMode,
	maxLines: number,
	maxChars: number,
): string {
	const result = buildPreview(content, { maxLines, maxChars, mode });
	if (!result.preview) return "";
	const note = result.truncated
		? `\n\n[truncated: showing ${result.previewLines}/${result.totalLines} lines, ${result.previewChars}/${result.totalChars} chars]`
		: "";
	return `${label}\n\n${result.preview}${note}`;
}

export interface ScratchpadItem {
	done: boolean;
	text: string;
	meta: string;
}
export function parseScratchpad(content: string): ScratchpadItem[] {
	const items: ScratchpadItem[] = [];
	const lines = content.split("\n");
	for (let i = 0; i < lines.length; i++) {
		const match = lines[i].match(/^- \[([ xX])\] (.+)$/);
		if (match) {
			items.push({
				done: match[1].toLowerCase() === "x",
				text: match[2],
				meta: i > 0 && /^<!--.*-->$/.test(lines[i - 1]) ? lines[i - 1] : "",
			});
		}
	}
	return items;
}
export function serializeScratchpad(items: ScratchpadItem[]): string {
	const lines: string[] = ["# Scratchpad", ""];
	for (const item of items) {
		if (item.meta) lines.push(item.meta);
		lines.push(`- ${item.done ? "[x]" : "[ ]"} ${item.text}`);
	}
	return `${lines.join("\n")}\n`;
}
const SCRATCHPAD_ITEM_REGEX = /^- \[([ xX])\] (.+)$/;
const SCRATCHPAD_META_COMMENT_REGEX = /^<!-- \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \[[^\]\r\n]+\] -->$/;
const MEMORY_ENTRY_META_COMMENT_REGEX =
	/^<!-- (?:(?:last updated: )?\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}|HANDOFF \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) \[[^\]\r\n]+\] -->$/;
const RECOVERY_ID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
export type MemoryTarget = "long_term" | "daily";
export interface RecoveryRecord {
	version: 1;
	id: string;
	createdAt: string;
	target: MemoryTarget;
	date?: string;
	removedContent: string[];
	restoredAt?: string;
}
export function scratchpadAdd(content: string, text: string, meta: string): string {
	if (!content.trim()) return serializeScratchpad([{ done: false, text, meta }]);
	return `${content.replace(/\n+$/, "")}\n${meta}\n- [ ] ${text}\n`;
}
export function scratchpadToggle(content: string, needle: string, done: boolean): { content: string; matched: boolean } {
	const lines = content.split("\n");
	const lower = needle.toLowerCase();
	for (let i = 0; i < lines.length; i++) {
		const m = lines[i].match(SCRATCHPAD_ITEM_REGEX);
		if (!m) continue;
		if ((m[1].toLowerCase() === "x") === done) continue;
		if (!m[2].toLowerCase().includes(lower)) continue;
		lines[i] = `- [${done ? "x" : " "}] ${m[2]}`;
		return { content: lines.join("\n"), matched: true };
	}
	return { content, matched: false };
}
export function scratchpadClearDone(content: string): { content: string; removed: number } {
	const lines = content.split("\n");
	const out: string[] = [];
	let removed = 0;
	for (const line of lines) {
		const m = line.match(SCRATCHPAD_ITEM_REGEX);
		if (m && m[1].toLowerCase() === "x") {
			removed++;
			if (out.length > 0 && SCRATCHPAD_META_COMMENT_REGEX.test(out[out.length - 1])) out.pop();
			continue;
		}
		out.push(line);
	}
	return { content: out.join("\n"), removed };
}
export function forgetBlocks(content: string, match: string): { content: string; removed: string[] } {
	const needle = match.trim().toLowerCase();
	if (!needle) return { content, removed: [] };
	const newline = content.includes("\r\n") ? "\r\n" : "\n";
	const normalizedContent = content.replace(/\r\n?/g, "\n").replace(/^\uFEFF/, "");
	const blocks: string[] = [];
	let currentLines: string[] = [];
	let currentIsStamped = false;
	const flushCurrent = () => {
		const current = currentLines.join("\n").trim();
		if (!current) return;
		if (currentIsStamped) blocks.push(current);
		else blocks.push(...current.split(/\n{2,}/).map((block) => block.trim()).filter(Boolean));
	};
	for (const line of normalizedContent.split("\n")) {
		if (MEMORY_ENTRY_META_COMMENT_REGEX.test(line)) {
			flushCurrent();
			currentLines = [line];
			currentIsStamped = true;
		} else currentLines.push(line);
	}
	flushCurrent();
	const kept: string[] = [];
	const removed: string[] = [];
	for (const block of blocks) {
		if (block.toLowerCase().includes(needle)) removed.push(block);
		else kept.push(block);
	}
	if (removed.length === 0) return { content, removed };
	const joined = kept.join("\n\n").trim();
	return {
		content: joined ? `${joined}\n`.replace(/\n/g, newline) : "",
		removed: removed.map((block) => block.replace(/\n/g, newline)),
	};
}
function recoveryPath(recoveryId: string): string | null {
	if (!RECOVERY_ID_REGEX.test(recoveryId)) return null;
	return path.join(recoveryDir(), `${recoveryId}.json`);
}
function isRecoveryRecord(value: unknown): value is RecoveryRecord {
	if (!value || typeof value !== "object") return false;
	const record = value as Partial<RecoveryRecord>;
	return (
		record.version === 1 &&
		typeof record.id === "string" &&
		RECOVERY_ID_REGEX.test(record.id) &&
		(record.target === "long_term" || record.target === "daily") &&
		(record.target !== "daily" || (typeof record.date === "string" && isValidDailyDate(record.date))) &&
		Array.isArray(record.removedContent) &&
		record.removedContent.length > 0 &&
		record.removedContent.every((entry) => typeof entry === "string")
	);
}
export function writeRecoveryRecord(
	target: MemoryTarget,
	date: string | undefined,
	removedContent: string[],
): RecoveryRecord {
	const record: RecoveryRecord = {
		version: 1,
		id: randomUUID(),
		createdAt: new Date().toISOString(),
		target,
		...(date ? { date } : {}),
		removedContent,
	};
	const filePath = recoveryPath(record.id);
	if (!filePath) throw new Error("Failed to create a valid recovery ID.");
	fs.writeFileSync(filePath, `${JSON.stringify(record, null, 2)}\n`, { encoding: "utf-8", flag: "wx" });
	return record;
}
export function readRecoveryRecord(recoveryId: string): { record: RecoveryRecord; filePath: string } | null {
	const filePath = recoveryPath(recoveryId);
	if (!filePath) return null;
	const content = readFileSafe(filePath);
	if (!content) return null;
	try {
		const record: unknown = JSON.parse(content);
		if (!isRecoveryRecord(record) || record.id !== recoveryId) return null;
		return { record, filePath };
	} catch {
		return null;
	}
}
export function recoveryFilePath(id: string): string | null {
	return recoveryPath(id);
}

export function buildMemoryContext(searchResults?: string): string {
	ensureDirs();
	const sections: string[] = [];
	const scratchpad = readFileSafe(scratchpadFile());
	if (scratchpad?.trim()) {
		const openItems = parseScratchpad(scratchpad).filter((i) => !i.done);
		if (openItems.length > 0) {
			const section = formatContextSection(
				"## SCRATCHPAD.md (working context)",
				serializeScratchpad(openItems),
				"start",
				CONTEXT_SCRATCHPAD_MAX_LINES,
				CONTEXT_SCRATCHPAD_MAX_CHARS,
			);
			if (section) sections.push(section);
		}
	}
	const today = todayStr();
	const yesterday = yesterdayStr();
	const todayContent = readFileSafe(dailyPath(today));
	if (todayContent?.trim()) {
		const section = formatContextSection(
			`## Daily log: ${today} (today)`,
			todayContent,
			"end",
			CONTEXT_DAILY_MAX_LINES,
			CONTEXT_DAILY_MAX_CHARS,
		);
		if (section) sections.push(section);
	}
	if (searchResults?.trim()) {
		const section = formatContextSection(
			"## Relevant memories (auto-retrieved)",
			searchResults,
			"start",
			80,
			2_500,
		);
		if (section) sections.push(section);
	}
	const longTerm = readFileSafe(memoryFile());
	if (longTerm?.trim()) {
		const section = formatContextSection(
			"## MEMORY.md (long-term)",
			longTerm,
			"middle",
			CONTEXT_LONG_TERM_MAX_LINES,
			CONTEXT_LONG_TERM_MAX_CHARS,
		);
		if (section) sections.push(section);
	}
	const yesterdayContent = readFileSafe(dailyPath(yesterday));
	if (yesterdayContent?.trim()) {
		const section = formatContextSection(
			`## Daily log: ${yesterday} (yesterday)`,
			yesterdayContent,
			"end",
			CONTEXT_DAILY_MAX_LINES,
			CONTEXT_DAILY_MAX_CHARS,
		);
		if (section) sections.push(section);
	}
	if (sections.length === 0) return "";
	const context = `# Memory\n\n${sections.join("\n\n---\n\n")}`;
	if (context.length > CONTEXT_MAX_CHARS) {
		const result = buildPreview(context, {
			maxLines: Number.POSITIVE_INFINITY,
			maxChars: CONTEXT_MAX_CHARS,
			mode: "start",
		});
		const note = result.truncated
			? `\n\n[truncated overall context: showing ${result.previewChars}/${result.totalChars} chars]`
			: "";
		return `${result.preview}${note}`;
	}
	return context;
}

export function memoryPaths() {
	return {
		dir: memoryDir(),
		longTerm: memoryFile(),
		scratchpad: scratchpadFile(),
		daily: dailyDir(),
		recovery: recoveryDir(),
	};
}

export function getMemoryInventory() {
	const longTerm = readFileSafe(memoryFile()) ?? "";
	const scratchpad = readFileSafe(scratchpadFile()) ?? "";
	const items = parseScratchpad(scratchpad);
	let dailyFiles: string[] = [];
	try {
		dailyFiles = fs.readdirSync(dailyDir()).filter((f) => f.endsWith(".md")).sort();
	} catch {
		dailyFiles = [];
	}
	return {
		dir: memoryDir(),
		longTermChars: longTerm.trim().length,
		scratchpadOpen: items.filter((i) => !i.done).length,
		scratchpadTotal: items.length,
		dailyCount: dailyFiles.length,
		latestDaily: dailyFiles.length ? dailyFiles[dailyFiles.length - 1].replace(/\.md$/, "") : null,
	};
}

export function qmdInstallInstructions(): string {
	return (
		"memory_search requires qmd.\n" +
		`Install qmd (either works):\n` +
		"  npm install -g @tobilu/qmd        # no Bun needed\n" +
		"Then set up the collection once:\n" +
		`  qmd collection add ${memoryDir()} --name pi-memory\n` +
		"  qmd embed"
	);
}

function stripAnsi(text: string): string {
	return text
		.replace(/\u001b\[[0-9;?]*[ -/]*[@-~]/g, "")
		.replace(/\u001b\][^\u0007]*(\u0007|\u001b\\)/g, "");
}
function parseQmdJson(stdout: string): unknown {
	const trimmed = stdout.trim();
	if (!trimmed) return [];
	if (trimmed === "No results found." || trimmed === "No results found") return [];
	const cleaned = stripAnsi(stdout);
	const lines = cleaned.split(/\r?\n/);
	const startLine = lines.findIndex((l) => {
		const s = l.trimStart();
		return s.startsWith("[") || s.startsWith("{");
	});
	if (startLine === -1) throw new Error(`Failed to parse qmd output: ${trimmed.slice(0, 200)}`);
	const jsonText = lines.slice(startLine).join("\n").trim();
	if (!jsonText) return [];
	return JSON.parse(jsonText);
}

let qmdAvailable: boolean | null = null;
let collectionExists: boolean | null = null;

export async function detectQmd(): Promise<boolean> {
	if (qmdAvailable !== null) return qmdAvailable;
	try {
		await runExec("qmd", ["collection", "list"], { timeout: 15_000 });
		qmdAvailable = true;
	} catch {
		qmdAvailable = false;
	}
	return qmdAvailable;
}

export async function checkCollection(name = "pi-memory"): Promise<boolean> {
	if (collectionExists !== null) return collectionExists;
	try {
		const { stdout } = await runExec("qmd", ["collection", "list", "--json"], { timeout: 10_000 });
		let exists = false;
		try {
			const parsed = JSON.parse(stdout);
			if (Array.isArray(parsed)) {
				exists = parsed.some((entry) => {
					if (typeof entry === "string") return entry === name;
					return entry && typeof entry === "object" && (entry as { name?: string }).name === name;
				});
			} else exists = stdout.includes(name);
		} catch {
			exists = stdout.includes(name);
		}
		collectionExists = exists;
		return exists;
	} catch {
		collectionExists = false;
		return false;
	}
}

export async function setupQmdCollection(): Promise<boolean> {
	ensureDirs();
	try {
		await runExec("qmd", ["collection", "add", memoryDir(), "--name", "pi-memory"], { timeout: 15_000 });
		collectionExists = true;
		return true;
	} catch {
		return false;
	}
}

export interface QmdSearchResult {
	path?: string;
	file?: string;
	score?: number;
	content?: string;
	chunk?: string;
	snippet?: string;
	[key: string]: unknown;
}
export function getQmdResultPath(r: QmdSearchResult): string | undefined {
	return r.path ?? r.file;
}
export function getQmdResultText(r: QmdSearchResult): string {
	return r.content ?? r.chunk ?? r.snippet ?? "";
}
export function clampSearchLimit(value: number | undefined, fallback = 5, max = 25): number {
	if (typeof value !== "number" || !Number.isFinite(value)) return fallback;
	return Math.min(max, Math.max(1, Math.floor(value)));
}
export async function runQmdSearch(
	mode: "keyword" | "semantic" | "deep",
	query: string,
	limit: number,
): Promise<{ results: QmdSearchResult[]; stderr: string }> {
	const subcommand = mode === "keyword" ? "search" : mode === "semantic" ? "vsearch" : "query";
	const args = [subcommand, "--json", "-c", "pi-memory", "-n", String(limit), query];
	const timeout = Number(process.env.PI_MEMORY_QMD_SEARCH_TIMEOUT_MS) || 60_000;
	try {
		const { stdout, stderr } = await runExec("qmd", args, { timeout });
		const parsed = parseQmdJson(stdout);
		const results = Array.isArray(parsed)
			? (parsed as QmdSearchResult[])
			: ((parsed as { results?: QmdSearchResult[]; hits?: QmdSearchResult[] }).results ??
				(parsed as { hits?: QmdSearchResult[] }).hits ??
				[]);
		return { results, stderr };
	} catch (error) {
		const err = error as NodeJS.ErrnoException & { stderr?: string; killed?: boolean; message?: string };
		const cleaned = stripAnsi(err.stderr ?? "").trim();
		const message = stripAnsi(err.message ?? String(error)).trim();
		const hint = err.killed ? ` (qmd timed out after ${timeout / 1000}s — retry shortly)` : "";
		throw new Error(`${cleaned || message}${hint}`);
	}
}

let updateTimer: ReturnType<typeof setTimeout> | undefined;
let embedRunning = false;
export function scheduleQmdUpdate(): void {
	if (updateTimer) clearTimeout(updateTimer);
	updateTimer = setTimeout(() => {
		updateTimer = undefined;
		void (async () => {
			if (!(await detectQmd())) return;
			try {
				await runExec("qmd", ["update"], { timeout: 30_000 });
				if (embedRunning) return;
				embedRunning = true;
				try {
					await runExec("qmd", ["embed"], { timeout: 600_000 });
				} finally {
					embedRunning = false;
				}
			} catch {
				// best-effort index refresh
			}
		})();
	}, 500);
}
export function ensureQmdEmbed(): boolean {
	if (embedRunning) return true;
	embedRunning = true;
	void runExec("qmd", ["embed"], { timeout: 600_000 }).finally(() => {
		embedRunning = false;
	});
	return true;
}
