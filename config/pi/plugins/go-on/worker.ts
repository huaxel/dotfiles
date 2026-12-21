import { contribute, defineFacet, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension, GenerationTask, hook, ToolTask } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { goOnPlugin } from "./plugin.ts";
import {
	decideAfterAnswer,
	freshState,
	GO_ON,
	MAX_NUDGES,
	parseGoOnCommand,
	type GoOnState,
} from "./lib/auto.ts";

const states = new Map<string, GoOnState>();
const processedCommands = new Set<string>();

function stateFor(conversationId: string): GoOnState {
	let state = states.get(conversationId);
	if (state === undefined) {
		state = freshState();
		states.set(conversationId, state);
	}
	return state;
}

function ok(text: string) {
	return { output: [{ type: "text" as const, text }] };
}

function messageText(content: unknown): string {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return (content as Array<{ type?: string; text?: string }>)
		.filter((item) => item?.type === "text")
		.map((item) => item.text ?? "")
		.join("\n");
}

function answerText(message: unknown): string {
	const content = (message as { content?: unknown } | undefined)?.content;
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	return (content as Array<{ type?: string; text?: string }>)
		.filter((item) => item?.type === "text")
		.map((item) => item.text ?? "")
		.join("\n");
}

function armCommand(conversationId: string, state: GoOnState): void {
	if (!state.armed) {
		state.armed = true;
		state.nudges = 0;
		state.verbalStreak = 0;
		state.toolsSinceSettle = false;
	}
	state.nudges += 1;
	state.toolsSinceSettle = false;
}

function goOnTool() {
	return defineTool({
		name: "go_on",
		direct: true,
		description:
			"Control go-on autonomous continuation auto mode for this conversation. Actions: 'start' arms auto mode (it keeps continuing toward the original outcome after each settled run until done, blocked, aborted, or the 15-nudge cap); 'stop' disarms; 'status' reports armed state and nudge count.",
		parameters: obj({
			action: oneOf("start", "stop", "status"),
		}),
		execute: async (params, api) => {
			const conversationId = String(api.conversationId);
			const state = stateFor(conversationId);
			if (params.action === "status") {
				return ok(
					state.armed
						? `Go-on auto mode is ON (${state.nudges}/${MAX_NUDGES} nudges used).`
						: "Go-on auto mode is OFF.",
				);
			}
			if (params.action === "stop") {
				state.armed = false;
				state.toolsSinceSettle = false;
				state.verbalStreak = 0;
				return ok("Go-on auto mode OFF.");
			}
			if (!state.armed) {
				state.armed = true;
				state.nudges = 0;
				state.verbalStreak = 0;
				state.toolsSinceSettle = false;
			}
			return ok("Go-on auto mode ON — continuing after this run toward the original outcome.");
		},
	});
}

const generationHooks = hook(GenerationTask, {
	beforeRequest: (request, api) => {
		const conversationId = String(api.conversationId);
		const state = stateFor(conversationId);
		let index = -1;
		for (let i = request.messages.length - 1; i >= 0; i--) {
			if ((request.messages[i] as { role?: string }).role === "user") {
				index = i;
				break;
			}
		}
		if (index === -1) return undefined;
		const user = request.messages[index] as { role: string; content: unknown; timestamp?: number };
		const text = messageText(user.content);
		const command = parseGoOnCommand(text);
		if (command === undefined) return undefined;
		let reply = command.reply;
		const key = `${conversationId}:${user.timestamp ?? text}`;
		if (!processedCommands.has(key)) {
			processedCommands.add(key);
			if (command.action === "on") {
				armCommand(conversationId, state);
			} else if (command.action === "off") {
				state.armed = false;
				state.toolsSinceSettle = false;
				state.verbalStreak = 0;
			} else if (state.armed) {
				state.armed = false;
				state.toolsSinceSettle = false;
				state.verbalStreak = 0;
				reply = "[go-on auto mode stopped]";
			} else {
				armCommand(conversationId, state);
			}
		}
		const messages = [...request.messages];
		messages[index] = { ...user, content: reply } as never;
		return { messages };
	},
	onYield: (answer, api) => {
		const conversationId = String(api.conversationId);
		const state = stateFor(conversationId);
		if (!state.armed) return undefined;
		const stopReason = (answer as { stopReason?: string }).stopReason;
		const decision = decideAfterAnswer(state, { text: answerText(answer), stopReason });
		if (decision.kind === "disarm") {
			state.armed = false;
			state.toolsSinceSettle = false;
			state.verbalStreak = 0;
			return undefined;
		}
		state.nudges += 1;
		return { kind: "continue" as const, continue: GO_ON };
	},
	onRunEnd: (end, api) => {
		const conversationId = String(api.conversationId);
		const state = states.get(conversationId);
		if (state === undefined) return;
		if (end.kind === "unanswered") {
			state.armed = false;
			state.toolsSinceSettle = false;
			state.verbalStreak = 0;
		}
	},
});

const toolHooks = hook(ToolTask, {
	afterTool: (_call, _result, api) => {
		const state = stateFor(String(api.conversationId));
		state.toolsSinceSettle = true;
		return undefined;
	},
});

export default defineFacet((host) => {
	contribute(host, goOnPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: goOnPlugin.id("agent"),
				tools: [goOnTool()],
				hooks: [generationHooks, toolHooks],
			}),
		]);
	});
});
