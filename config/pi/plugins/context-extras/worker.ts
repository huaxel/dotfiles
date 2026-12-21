import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { contribute, defineFacet, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension, GenerationTask, hook, section } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { dedupProjectInstructions } from "./lib/dedup.ts";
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

export default defineFacet((host) => {
	contribute(host, contextExtrasPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: contextExtrasPlugin.id("agent"),
				tools: [pinTool()],
				sections: [
					section("pinned-constraints", (input) => pinsSectionText(String((input as { conversationId?: unknown }).conversationId ?? ""))),
				],
				hooks: [
					hook(GenerationTask, {
						beforeRequest: ({ messages }) => {
							const deduped = dedupProjectInstructions(messages as never);
							return deduped === messages ? undefined : { messages: deduped as never };
						},
					}),
				],
			}),
		]);
	});
});
