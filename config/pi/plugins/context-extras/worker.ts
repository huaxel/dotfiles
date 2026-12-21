import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { contribute, defineFacet, int, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension, GenerationTask, hook, section } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { dedupProjectInstructions } from "./lib/dedup.ts";
import { addNote, listNotesText, notesText, type WorkingNote } from "./lib/notes.ts";
import {
	applyFold,
	archivePut,
	estimateTokens,
	findArchived,
	foldStub,
	label,
	resolveResult,
	resultRefs,
	unfoldSlice,
	type ArchivedOriginal,
	type MessageLike,
} from "./lib/projection.ts";
import { contextExtrasPlugin } from "./plugin.ts";

const ok = (text: string) => ({ output: [{ type: "text" as const, text }] });
const fail = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });

function pinsDir(): string {
	return path.join(process.env.HOME ?? os.homedir(), ".pi", "agent", "context-pins");
}
function pinsPath(conversationId: string): string | null {
	const safe = String(conversationId).replace(/[^A-Za-z0-9._-]/g, "_");
	if (!safe) return null;
	return path.join(pinsDir(), `${safe}.json`);
}
function readPins(conversationId: string): string[] {
	const file = pinsPath(conversationId);
	if (!file) return [];
	try {
		const parsed: unknown = JSON.parse(fs.readFileSync(file, "utf-8"));
		return Array.isArray(parsed) ? parsed.filter((item): item is string => typeof item === "string") : [];
	} catch {
		return [];
	}
}
function writePins(conversationId: string, pins: string[]): void {
	const file = pinsPath(conversationId);
	if (!file) throw new Error("Invalid conversation id");
	fs.mkdirSync(pinsDir(), { recursive: true });
	fs.writeFileSync(file, `${JSON.stringify(pins, null, 2)}\n`, "utf-8");
}

function pinTool() {
	return defineTool({
		name: "pin",
		direct: true,
		description:
			"Manage session-scoped pinned constraints that stay verbatim in the prompt until removed. Actions: 'list' shows pins; 'add' pins `text` (deduplicated); 'remove' unpins `text` (exact or unique substring match); 'clear' removes all pins for this conversation.",
		parameters: obj({
			action: oneOf("list", "add", "remove", "clear"),
			text: opt(str()),
		}),
		execute: async (params, api) => {
			const conversationId = String(api.conversationId);
			const pins = readPins(conversationId);
			if (params.action === "list") {
				return ok(pins.length ? pins.map((pin, i) => `${i + 1}. ${pin}`).join("\n") : "No pinned constraints.");
			}
			if (params.action === "clear") {
				writePins(conversationId, []);
				return ok(pins.length ? `Cleared ${pins.length} pinned constraint(s).` : "No pinned constraints to clear.");
			}
			const text = params.text?.trim();
			if (!text) return fail(`Error: 'text' is required for ${params.action}.`);
			if (params.action === "add") {
				if (pins.includes(text)) return ok(`Already pinned: ${text}`);
				const next = [...pins, text];
				writePins(conversationId, next);
				return ok(`Pinned: ${text}\n\nPinned constraints (${next.length}):\n${next.map((pin) => `- ${pin}`).join("\n")}`);
			}
			let index = pins.findIndex((pin) => pin === text);
			if (index === -1) {
				const matches = pins.map((pin, i) => (pin.toLowerCase().includes(text.toLowerCase()) ? i : -1)).filter((i) => i >= 0);
				if (matches.length === 1) index = matches[0];
				else if (matches.length > 1) return fail(`Multiple pinned constraints match "${text}"; use the exact text.`);
			}
			if (index === -1) return fail(`No pinned constraint matching "${text}".`);
			const removed = pins[index];
			const next = pins.filter((_, i) => i !== index);
			writePins(conversationId, next);
			return ok(`Unpinned: ${removed}\n\nRemaining pinned constraints (${next.length}):\n${next.length ? next.map((pin) => `- ${pin}`).join("\n") : "(none)"}`);
		},
	});
}

function pinsSectionText(conversationId: string): string | undefined {
	const pins = readPins(conversationId);
	if (pins.length === 0) return undefined;
	return `## Pinned constraints\n\nKeep these constraints verbatim unless the person changes or unpins them:\n\n${pins.map((pin) => `- ${pin}`).join("\n")}`;
}


const notesByConversation = new Map<string, WorkingNote[]>();
function workingNotes(conversationId: string): WorkingNote[] {
	let notes = notesByConversation.get(conversationId);
	if (notes === undefined) {
		notes = [];
		notesByConversation.set(conversationId, notes);
	}
	return notes;
}

function projectionNoteTool() {
	return defineTool({
		name: "projection_note",
		direct: true,
		description:
			"Manage a bounded session ledger (up to 10 notes of 200 chars) appended to each request as <working-notes>. action add (kind: fact, dead_end, decision, open; text), remove (1-based index), or list. For findings, decisions, dead ends, and open questions. Never edits the session.",
		parameters: obj({
			action: str(),
			kind: opt(str()),
			text: opt(str()),
			index: opt(int()),
		}),
		execute: async (params, api) => {
			const conversationId = String(api.conversationId);
			const notes = workingNotes(conversationId);
			const action = params.action.trim().toLowerCase();
			if (action === "list") return ok(listNotesText(notes));
			if (action === "remove") {
				const index = params.index;
				if (typeof index !== "number" || !Number.isInteger(index) || index < 1 || index > notes.length) {
					return fail(`No working note at index ${index ?? "missing"}. Use projection_note action "list" to see entries.`);
				}
				const [removed] = notes.splice(index - 1, 1);
				return ok(`Removed note ${index} [${removed.kind}]: ${removed.text}. Remaining: ${notes.length}.`);
			}
			if (action !== "add") return fail('projection_note action must be "add", "remove", or "list".');
			const result = addNote(notes, params.kind, params.text);
			if ("error" in result) return fail(result.error);
			if (result.duplicate) return ok(`Already noted [${result.added.kind}]: ${result.added.text}.`);
			return ok(`Added note ${notes.length} [${result.added.kind}]: ${result.added.text}.`);
		},
	});
}


interface ProjectionState {
	archive: Map<string, ArchivedOriginal>;
	archiveState: { chars: number };
	nextSerial: number;
	scopes: { openCallId: string; openAt: number; goal: string }[];
	lastMessages: readonly MessageLike[];
}
const projectionStates = new Map<string, ProjectionState>();
function projectionStateFor(conversationId: string): ProjectionState {
	let state = projectionStates.get(conversationId);
	if (state === undefined) {
		state = { archive: new Map(), archiveState: { chars: 0 }, nextSerial: 0, scopes: [], lastMessages: [] };
		projectionStates.set(conversationId, state);
	}
	return state;
}

function projectionStateTool() {
	return defineTool({
		name: "projection_state",
		direct: true,
		description:
			"Report this conversation's manual projection state: folded or scoped tool results restorable verbatim, active open scopes, and working notes. Read-only; the saved session is never edited.",
		parameters: obj({}),
		execute: async (_params, api) => {
			const conversationId = String(api.conversationId);
			const state = projectionStateFor(conversationId);
			const lines = ["Request projection: manual folds and scopes (request-only; saved session never edited)."];
			if (state.archive.size > 0) {
				const entries = [...state.archive.values()];
				const shown = entries.slice(-8).map(label).join("; ");
				const more = entries.length > 8 ? ` and ${entries.length - 8} older` : "";
				lines.push(`Folded results, restorable verbatim (${entries.length}): ${shown}${more}. Call projection_unfold with one label.`);
			} else {
				lines.push("No folded tool results yet.");
			}
			if (state.scopes.length > 0) {
				lines.push(`Open scope: ${state.scopes.map((scope) => `"${scope.goal}"`).join(" > ")}; close it with projection_scope action "close" and a one-line result.`);
			}
			const notes = workingNotes(conversationId);
			if (notes.length > 0) {
				lines.push(`Working notes (${notes.length}): ${notes.map((note, index) => `${index + 1}. [${note.kind}] ${note.text}`).join(" ")}`);
			}
			return ok(lines.join("\n"));
		},
	});
}

function projectionUnfoldTool() {
	return defineTool({
		name: "projection_unfold",
		direct: true,
		description:
			"Return one folded tool result verbatim, addressed by its projection_state label (#3), call id, or tool/target substring. Clears the fold so the next request sees the original. Long results paginate with a cursor. Never edits the session.",
		parameters: obj({
			target: str(),
			cursor: opt(str()),
		}),
		execute: async (params, api) => {
			const state = projectionStateFor(String(api.conversationId));
			if (state.archive.size === 0) {
				return ok("Nothing has been folded in this session yet, so no original is stored. A fresh read-only check gives current contents.");
			}
			const found = findArchived(params.target, state.archive);
			if (found.kind === "none") {
				const available = [...state.archive.values()].slice(-8).map(label).join("; ");
				return ok(`No folded result matches "${params.target}". Restorable: ${available}.`);
			}
			if (found.kind === "many") {
				const candidates = found.entries.slice(0, 6).map(label).join("; ");
				return ok(`"${params.target}" matches ${found.entries.length} folded results: ${candidates}. Repeat the call with one label.`);
			}
			return ok(unfoldSlice(found.entry, params.cursor).text);
		},
	});
}

function projectionFoldTool() {
	return defineTool({
		name: "projection_fold",
		direct: true,
		description:
			"Replace one finished tool result with your one-line note (at most 400 chars) in subsequent requests, restorable with projection_unfold. The stored session is never edited. Applies on the next request.",
		parameters: obj({
			target: str(),
			note: str(),
		}),
		execute: async (params, api) => {
			const note = params.note.replace(/\s+/g, " ").trim();
			if (note.length === 0 || note.length > 400) return fail("A fold note must be 1 to 400 characters after trimming.");
			const state = projectionStateFor(String(api.conversationId));
			const refs = resultRefs(state.lastMessages);
			if (refs.length === 0) return fail("No tool result is available to fold yet; fold one after a request has run.");
			const found = resolveResult(params.target, refs, state.archive);
			if (found.kind === "none") return fail(`No tool result matches "${params.target}".`);
			if (found.kind === "many") {
				const candidates = found.refs.slice(0, 6).map((item) => `${item.id} ${item.tool}${item.target ? ` ${item.target}` : ""}`).join("; ");
				return fail(`"${params.target}" matches ${found.refs.length} tool results: ${candidates}. Repeat the call with one tool-call id.`);
			}
			const ref = found.ref;
			const previous = state.archive.get(ref.id);
			const serial = previous?.serial ?? ++state.nextSerial;
			const text = ref.text.length > 0 ? ref.text : previous?.text ?? "";
			archivePut(state.archive, {
				id: ref.id,
				tool: ref.tool,
				target: ref.target,
				tokens: estimateTokens(text),
				serial,
				text,
				note,
			}, state.archiveState);
			return ok(`Folded #${serial} ${ref.tool}${ref.target ? ` ${ref.target}` : ""} to: "${note}". The original stays in the session; projection_unfold #${serial} restores it. Applies on the next request.`);
		},
	});
}

function projectionScopeTool() {
	return defineTool({
		name: "projection_scope",
		direct: true,
		description:
			"Mark a subtask boundary. action open (goal) before multi-step work; action close (result) after it, collapsing unpinned tool results inside the span to notes restorable with projection_unfold. Never edits the session.",
		parameters: obj({
			action: str(),
			goal: opt(str()),
			result: opt(str()),
		}),
		execute: async (params, api) => {
			const conversationId = String(api.conversationId);
			const state = projectionStateFor(conversationId);
			const action = params.action.trim().toLowerCase();
			if (action === "open") {
				const goal = (params.goal ?? "").replace(/\s+/g, " ").trim();
				if (goal.length === 0 || goal.length > 200) return fail("Opening a scope requires a goal of 1 to 200 characters.");
				state.scopes.push({ openCallId: api.callId, openAt: Date.now(), goal });
				return ok(`Opened scope "${goal}". Do the work, then call projection_scope with action "close" and a one-line result; unpinned tool results produced inside the scope collapse to notes and stay restorable with projection_unfold.`);
			}
			if (action !== "close") return fail('projection_scope action must be "open" or "close".');
			const result = (params.result ?? "").replace(/\s+/g, " ").trim();
			if (result.length === 0 || result.length > 400) return fail("Closing a scope requires a result of 1 to 400 characters.");
			const scope = state.scopes.pop();
			if (!scope) return fail('No open scope to close. Call projection_scope with action "open" and a goal first.');
			const messages = state.lastMessages as unknown as readonly (MessageLike & { timestamp?: number })[];
			const hasCall = (message: MessageLike, id: string) => Array.isArray(message.content)
				&& (message.content as Array<Record<string, unknown>>).some((block) => block?.type === "toolCall" && block.id === id);
			const openIndex = messages.findIndex((message) => hasCall(message, scope.openCallId));
			const useTimeFallback = openIndex < 0;
			const closeIndex = openIndex < 0 ? -1 : messages.findIndex((message, index) => index > openIndex && hasCall(message, api.callId));
			const end = closeIndex > openIndex ? closeIndex : messages.length;
			const refs = new Map(resultRefs(messages).map((ref) => [ref.id, ref]));
			const isProjectionControl = (ref: { tool: string; args: Readonly<Record<string, unknown>> | undefined }) => {
				if (ref.tool.startsWith("projection_")) return true;
				const code = ref.args?.code;
				return ref.tool === "codemode" && typeof code === "string" && /\bprojection_(scope|fold|state|unfold|note)\b/.test(code);
			};
			let folded = 0;
			for (let index = 0; index < messages.length; index += 1) {
				if (!useTimeFallback && index <= openIndex) continue;
				if (useTimeFallback && index >= end) continue;
				const message = messages[index]!;
				if (useTimeFallback) {
					if (typeof message.timestamp !== "number" || message.timestamp < scope.openAt) continue;
				}
				if (message.role !== "toolResult" || typeof message.toolCallId !== "string") continue;
				const ref = refs.get(message.toolCallId);
				if (!ref || ref.text.length === 0) continue;
				if (isProjectionControl(ref)) continue;
				const previous = state.archive.get(ref.id);
				const serial = previous?.serial ?? ++state.nextSerial;
				const noteRaw = folded === 0 ? `scope "${scope.goal}": ${result}` : `scope "${scope.goal}" detail`;
				const note = noteRaw.length > 400 ? `${noteRaw.slice(0, 399)}…` : noteRaw;
				archivePut(state.archive, {
					id: ref.id,
					tool: ref.tool,
					target: ref.target,
					tokens: estimateTokens(ref.text),
					serial,
					text: ref.text,
					note,
				}, state.archiveState);
				folded += 1;
			}
			return ok(folded === 0
				? `Closed scope "${scope.goal}": ${result}. No unpinned tool results were found in the span to collapse.`
				: `Closed scope "${scope.goal}": ${result}. Collapsed ${folded} tool result${folded === 1 ? "" : "s"} to notes; they apply on the next request, and projection_unfold restores any of them.`);
		},
	});
}

export default defineFacet((host) => {
	contribute(host, contextExtrasPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: contextExtrasPlugin.id("agent"),
				tools: [pinTool(), projectionNoteTool(), projectionStateTool(), projectionUnfoldTool(), projectionFoldTool(), projectionScopeTool()],
				sections: [
					section("pinned-constraints", (input) => pinsSectionText(String((input as { conversationId?: unknown }).conversationId ?? ""))),
				],
				hooks: [
					hook(GenerationTask, {
						beforeRequest: ({ messages }, api) => {
							const conversationId = String(api.conversationId);
							const state = projectionStateFor(conversationId);
							state.lastMessages = messages as never;
							const deduped = dedupProjectInstructions(messages as never);
							let working = deduped as unknown as MessageLike[];
							let changed = deduped !== messages;
							const foldedMessages = working.map((message) => {
								if ((message as { role?: string }).role !== "toolResult") return message;
								const toolCallId = (message as { toolCallId?: unknown }).toolCallId;
								if (typeof toolCallId !== "string") return message;
								const entry = state.archive.get(toolCallId);
								if (entry?.note === undefined) return message;
								changed = true;
								return applyFold(message, entry);
							});
							if (changed) working = foldedMessages;
							const ledger = notesText(workingNotes(conversationId));
							const trailing = ledger === undefined
								? []
								: [{ role: "user", content: [{ type: "text", text: ledger }], timestamp: Date.now() }];
							if (!changed && trailing.length === 0) return undefined;
							return { messages: [...working, ...trailing] as never };
						},
					}),
				],
			}),
		]);
	});
});
