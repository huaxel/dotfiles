// Behavioral tests for answer.ts (minimal /answer: extract questions, ask them
// with plain input/select dialogs, send the answers back).
// Run from the repo root: node pi/agent/extensions/answer.test.mjs
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";
import { makeCtx, makePiHarness, runTests } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const { initTheme } = await import("@earendil-works/pi-coding-agent");
initTheme("dark", false);

const {
	default: answerExtension,
	toExtractedQuestion,
	parseExtractionResult,
	lastAssistantText,
	formatAnswers,
} = await import(new URL("./answer.ts", import.meta.url));

const JS_TWO_QUESTIONS =
	'```json\n{"questions":[{"question":"Which database?","context":"Both work here","options":["Postgres","SQLite"]},{"question":"Migrate now?"}]}\n```';

const branchWith = (text, stopReason = "stop") => [
	{ type: "message", message: { role: "user", content: [{ type: "text", text: "hi" }] } },
	{
		type: "message",
		message: {
			role: "assistant",
			stopReason,
			content: text ? [{ type: "text", text }] : [],
		},
	},
];

/** Fake pi + ctx for the /answer command with recording dialogs. */
function harness({
	text = "Which database should we use? And should we migrate now?",
	stopReason = "stop",
	completion = () => ({ stopReason: "stop", content: [{ type: "text", text: JS_TWO_QUESTIONS }] }),
	select = async () => "Postgres",
	input = async () => "not yet",
	mode = "tui",
	registry = {},
	model = { provider: "test-provider", id: "test-model" },
} = {}) {
	const h = makePiHarness();
	// Record the full message, not just its content, so details are testable.
	const sentRaw = [];
	const record = h.pi.sendMessage;
	h.pi.sendMessage = (msg, options) => {
		sentRaw.push({ msg, options });
		record(msg, options);
	};
	answerExtension(h.pi);
	const dialogs = [];
	const notifications = [];
	const calls = [];
	const ctx = makeCtx({
		mode,
		model,
		sessionManager: {
			getSessionId: () => "answer-test",
			getSessionFile: () => null,
			getBranch: () => branchWith(text, stopReason),
			getLeafId: () => null,
		},
		modelRegistry: {
			find: registry.find ?? (() => undefined),
			getApiKeyAndHeaders: async () => ({ ok: true }),
			// The extension must use the routed call: complete() streams a virtual
			// model without routing, which is the bug this guards against.
			complete: () => {
				throw new Error("complete() does not route virtual models");
			},
			streamSimple: (usedModel, request) => ({
				result: async () => {
					calls.push({ model: usedModel, request });
					return completion();
				},
			}),
		},
		ui: {
			notify: (message, type) => notifications.push({ message, type }),
			select: async (title, options) => {
				dialogs.push({ kind: "select", title, options });
				return select({ title, options });
			},
			input: async (title) => {
				dialogs.push({ kind: "input", title });
				return input({ title });
			},
		},
	});
	return { h, ctx, dialogs, notifications, calls, sentRaw };
}

await runTests({
	"plain question parsed"() {
		const q = toExtractedQuestion({ question: "A?" });
		if (q?.question !== "A?") throw new Error("plain question");
	},
	"context kept"() {
		if (toExtractedQuestion({ question: "A?", context: "ctx" })?.context !== "ctx") throw new Error("context");
	},
	"options parsed and capped at six"() {
		const q = toExtractedQuestion({ question: "A?", options: ["1", "2", "3", "4", "5", "6", "7"] });
		if (q?.options?.length !== 6) throw new Error("cap");
	},
	"single option dropped"() {
		if (toExtractedQuestion({ question: "A?", options: ["only"] }).options !== undefined) throw new Error("single");
	},
	"non-string options filtered"() {
		const q = toExtractedQuestion({ question: "A?", options: ["ok", 42, "", "yes"] });
		if (q?.options?.length !== 2 || q.options[0] !== "ok") throw new Error("filter");
	},
	"invalid entries rejected"() {
		if (toExtractedQuestion(null) !== null) throw new Error("null");
		if (toExtractedQuestion({}) !== null) throw new Error("missing");
		if (toExtractedQuestion({ question: "   " }) !== null) throw new Error("blank");
		if (toExtractedQuestion({ question: "A?", options: "nope" })?.options !== undefined) throw new Error("non-array");
	},
	"fenced json parsed with options"() {
		const r = parseExtractionResult(JS_TWO_QUESTIONS);
		if (r?.questions?.length !== 2 || r.questions[0].options[0] !== "Postgres") throw new Error("fenced");
	},
	"prose and empty and garbage"() {
		if (parseExtractionResult('Sure! {"questions": [{"question": "A?"}]}')?.questions?.length !== 1) throw new Error("prose");
		if (parseExtractionResult('{"questions": []}')?.questions?.length !== 0) throw new Error("empty");
		if (parseExtractionResult("no json here") !== null) throw new Error("garbage");
		if (parseExtractionResult('{"questions": [{"nope": 1}]}') !== null) throw new Error("invalid entry");
	},
	"answer text formatting"() {
		const out = formatAnswers([{ question: "A?" }, { question: "B?" }], ["a", "  "]);
		if (out !== "Q: A?\nA: a\n\nQ: B?\nA: (no answer)") throw new Error(out);
	},
	async "last assistant text found"() {
		const { ctx } = harness();
		const source = lastAssistantText(ctx);
		if (!source.ok || !source.text.includes("Which database")) throw new Error(JSON.stringify(source));
	},
	async "options go to select, free-form to input, answers sent"() {
		const { h, ctx, dialogs } = harness();
		await h.runCommand("answer", "", ctx);
		if (dialogs.length !== 2) throw new Error(`dialogs ${dialogs.length}`);
		if (dialogs[0].kind !== "select" || dialogs[0].options[0] !== "Postgres") throw new Error("select");
		if (!dialogs[0].title.includes("Both work here")) throw new Error("context in title");
		if (dialogs[1].kind !== "input" || dialogs[1].title !== "Migrate now?") throw new Error("input");
		if (h.sent.length !== 1) throw new Error("sent");
	},
	async "selecting other switches to input"() {
		const { h, ctx, dialogs } = harness({ select: ({ options }) => options[options.length - 1] });
		await h.runCommand("answer", "", ctx);
		if (dialogs.map((d) => d.kind).join(",") !== "select,input,input") throw new Error(dialogs.map((d) => d.kind).join(","));
		if (h.sent.length !== 1) throw new Error("sent");
	},
	async "answers message shape"() {
		const { h, ctx, sentRaw } = harness();
		await h.runCommand("answer", "", ctx);
		if (sentRaw.length !== 1) throw new Error("count");
		const { msg, options } = sentRaw[0];
		if (msg.customType !== "answers") throw new Error("customType");
		if (msg.display !== true) throw new Error("display");
		if (!msg.content.startsWith("I answered your questions in the following way:")) throw new Error("prefix");
		if (!msg.content.includes("Q: Which database?\nA: Postgres")) throw new Error(msg.content);
		if (!msg.content.includes("Q: Migrate now?\nA: not yet")) throw new Error(msg.content);
		const pairs = msg.details?.answers;
		if (pairs?.length !== 2 || pairs[1].answer !== "not yet" || pairs[0].question !== "Which database?") {
			throw new Error(JSON.stringify(pairs));
		}
		if (options?.triggerTurn !== true) throw new Error("triggerTurn");
	},
	async "cancel sends nothing"() {
		const { h, ctx, notifications } = harness({ input: async () => undefined });
		await h.runCommand("answer", "", ctx);
		if (h.sent.length !== 0) throw new Error("sent");
		if (!notifications.some((n) => n.message === "Cancelled")) throw new Error(JSON.stringify(notifications));
	},
	async "no questions found"() {
		const { h, ctx, notifications } = harness({
			completion: () => ({ stopReason: "stop", content: [{ type: "text", text: '{"questions": []}' }] }),
		});
		await h.runCommand("answer", "", ctx);
		if (h.sent.length !== 0) throw new Error("sent");
		if (!notifications.some((n) => n.message.includes("No questions found"))) throw new Error(JSON.stringify(notifications));
	},
	async "invalid extraction JSON reported"() {
		const { h, ctx, notifications } = harness({
			completion: () => ({ stopReason: "stop", content: [{ type: "text", text: "no json" }] }),
		});
		await h.runCommand("answer", "", ctx);
		if (!notifications.some((n) => n.message.includes("invalid JSON"))) throw new Error(JSON.stringify(notifications));
	},
	async "incomplete last message rejected"() {
		const { h, ctx, notifications } = harness({ stopReason: "aborted" });
		await h.runCommand("answer", "", ctx);
		if (!notifications.some((n) => n.message.includes("incomplete (aborted)"))) throw new Error(JSON.stringify(notifications));
	},
	async "non-interactive mode rejected"() {
		const { h, ctx, notifications } = harness({ mode: "print" });
		await h.runCommand("answer", "", ctx);
		if (notifications.length !== 1 || notifications[0].type !== "error") throw new Error(JSON.stringify(notifications));
	},
	async "ctrl+. shortcut registered"() {
		const { h } = harness();
		if (!h.shortcuts.has("ctrl+.")) throw new Error("shortcut");
		if (!h.commands.has("answer")) throw new Error("command");
	},
	async "answers customType note injected into system prompt"() {
		const { h, ctx } = harness();
		const event = { systemPromptOptions: {} };
		await h.drive("before_agent_start", event, ctx);
		if (!event.systemPromptOptions.appendSystemPrompt?.includes('customType "answers"')) throw new Error("note");
	},
	async "PI_ANSWER_MODEL routes the extraction call"() {
		const cheap = { provider: "cheap-provider", id: "cheap-model" };
		const { h, ctx, calls } = harness({
			registry: { find: () => cheap },
			model: { provider: "test-provider", id: "test-model" },
		});
		process.env.PI_ANSWER_MODEL = "cheap-provider/cheap-model";
		try {
			await h.runCommand("answer", "", ctx);
		} finally {
			delete process.env.PI_ANSWER_MODEL;
		}
		if (calls[0]?.model !== cheap) throw new Error(JSON.stringify(calls[0]?.model));
	},
	async "session model used when no override"() {
		const { h, ctx, calls } = harness();
		await h.runCommand("answer", "", ctx);
		if (calls[0]?.model?.id !== "test-model") throw new Error(JSON.stringify(calls[0]?.model));
	},
	async "virtual session model goes through the routed call"() {
		const virtual = { provider: "blended", id: "deepseek-v4.1-flash", api: "pi-virtual" };
		const { h, ctx, calls, notifications } = harness({ model: virtual });
		await h.runCommand("answer", "", ctx);
		if (calls[0]?.model !== virtual) throw new Error(JSON.stringify(calls[0]?.model));
		if (notifications.some((n) => n.type === "error")) throw new Error(JSON.stringify(notifications));
		if (h.sent.length !== 1) throw new Error("answers not sent");
	},
	async "routing failure reported, not thrown"() {
		const virtual = { provider: "blended", id: "deepseek-v4.1-flash", api: "pi-virtual" };
		const { h, ctx, notifications } = harness({
			model: virtual,
			completion: () => {
				throw new Error("Virtual model blended/deepseek-v4.1-flash must be routed before streaming");
			},
		});
		await h.runCommand("answer", "", ctx);
		if (h.sent.length !== 0) throw new Error("sent");
		const errors = notifications.filter((n) => n.type === "error").map((n) => n.message);
		if (!errors.some((m) => m.includes("must be routed before streaming"))) throw new Error(JSON.stringify(errors));
	},
});

process.exit(process.exitCode ?? 0);
