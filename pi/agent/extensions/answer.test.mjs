// Behavioral tests for answer.ts pure helpers. Run: node pi/agent/extensions/answer.test.mjs
// (from the repo root). Registers a resolve hook so @earendil-works/* packages
// resolve from the pi install; no pi install needed beyond that.
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";
import { mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

// Disable the external quota resolver so extraction falls back deterministically
// to the current model in tests.
process.env.PI_ANSWER_QUOTA_RESOLVER = "/nonexistent/answer-quota-resolver.sh";

registerHooks({ resolve });

const { initTheme } = await import("@earendil-works/pi-coding-agent");
initTheme("dark", false);

const {
	default: answerExtension,
	parseExtractionResult,
	toExtractedQuestion,
	questionsMatch,
	loadAnswerDraft,
	saveAnswerDraft,
} = await import(new URL("./answer.ts", import.meta.url));

const assert = (cond, msg) => {
	if (!cond) {
		console.log("FAIL:", msg);
		process.exit(1);
	}
	console.log("ok:", msg);
};

assert(toExtractedQuestion({ question: "A?" })?.question === "A?", "plain question");
assert(toExtractedQuestion({ question: "A?", context: "ctx" })?.context === "ctx", "context kept");
assert(
	toExtractedQuestion({ question: "A?", options: ["X", "Y"] })?.options?.length === 2,
	"options parsed",
);
assert(
	toExtractedQuestion({ question: "A?", options: ["only"] }).options === undefined,
	"single option dropped",
);
const capped = toExtractedQuestion({
	question: "A?",
	options: ["1", "2", "3", "4", "5", "6", "7", "8"],
});
assert(capped.options.length === 6, "options capped at 6");
const mixed = toExtractedQuestion({ question: "A?", options: ["ok", 42, "", "yes"] });
assert(mixed.options.length === 2 && mixed.options[0] === "ok", "non-string options filtered");
assert(toExtractedQuestion(null) === null, "null rejected");
assert(toExtractedQuestion({}) === null, "missing question rejected");
assert(
	toExtractedQuestion({ question: "A?", options: "nope" })?.options === undefined,
	"non-array options ignored",
);

const fenced = '```json\n{"questions":[{"question":"DB?","options":["MySQL","PG"]}]}\n```';
const r1 = parseExtractionResult(fenced);
assert(
	r1?.questions?.length === 1 && r1.questions[0].options[0] === "MySQL",
	"fenced json parsed with options",
);
const r2 = parseExtractionResult('Sure! {"questions": [{"question": "A?"}]}');
assert(r2?.questions?.length === 1, "inline braces parsed");
const r3 = parseExtractionResult('{"questions": []}');
assert(r3?.questions?.length === 0, "empty questions parsed");
assert(parseExtractionResult("no json here") === null, "garbage returns null");
assert(parseExtractionResult('{"questions": [{"nope": 1}]}') === null, "invalid entry returns null");
const r4 = parseExtractionResult('{"questions":[{"question":"A?"},{"question":"B?","context":"c"}]}');
assert(
	r4?.questions?.length === 2 && r4.questions[1].context === "c",
	"multi-question order kept",
);

const tmpDir = mkdtempSync(path.join(tmpdir(), "answer-draft-"));
const draftPath = path.join(tmpDir, "draft.json");
const qs = [{ question: "A?" }, { question: "B?" }];
await saveAnswerDraft(draftPath, qs, ["answer a", ""]);
assert(questionsMatch(qs, [{ question: "A?" }, { question: "B?" }]), "matching draft questions accepted");
assert(!questionsMatch(qs, [{ question: "A?" }, { question: "C?" }]), "different draft questions rejected");
const draft = await loadAnswerDraft(draftPath);
assert(draft?.answers?.length === 2 && draft.answers[0] === "answer a", "draft roundtrip");
assert(await loadAnswerDraft(path.join(tmpDir, "missing.json")) === null, "missing draft returns null");
writeFileSync(draftPath, "not json");
assert(await loadAnswerDraft(draftPath) === null, "corrupt draft returns null");
rmSync(tmpDir, { recursive: true, force: true });

// Full /answer flow with a stubbed UI, model, and session branch.
const { makeCtx } = await import("./pi-test-harness.mjs");
const { default: answerExtensionForTest } = await import(new URL("./answer.ts", import.meta.url));
assert(answerExtensionForTest === answerExtension, "same extension module loaded");

const sent = [];
const registered = new Map();
const testPi = {
	on() {},
	registerCommand(name, def) {
		registered.set(name, def.handler);
	},
	registerShortcut(name, def) {
		registered.set(name, def.handler);
	},
	sendMessage(msg, options) {
		sent.push({ msg, options });
	},
};
answerExtension(testPi);
assert(typeof registered.get("answer") === "function", "/answer command registered");
assert(typeof registered.get("ctrl+.") === "function", "ctrl+. shortcut registered");

const tui = { requestRender() {} };
const theme = { fg: (_color, text) => text };
let customCalls = 0;
const flowDir = mkdtempSync(path.join(tmpdir(), "answer-flow-"));
const flowCtx = makeCtx({
	sessionManager: {
		getSessionId: () => "answer-test",
		getSessionFile: () => path.join(flowDir, "session.jsonl"),
		getBranch: () => [
			{
				type: "message",
				message: {
					role: "assistant",
					stopReason: "stop",
					content: [{ type: "text", text: "Which database should we use?" }],
				},
			},
		],
		getLeafId: () => null,
	},
	model: { provider: "test-provider", id: "test-model" },
	modelRegistry: {
		find: () => undefined,
		getApiKeyAndHeaders: () => Promise.resolve({ ok: true }),
		complete: () =>
			Promise.resolve({
				stopReason: "stop",
				content: [
					{
						type: "text",
						text: '```json\n{"questions":[{"question":"Which database?","context":"Both work here","options":["Postgres","SQLite"]}]}\n```',
					},
				],
			}),
	},
	ui: {
		custom: async (factory) => {
			customCalls += 1;
			if (customCalls === 1) {
				return await new Promise((resolve) => {
					const done = (value) => {
						try {
							loader?.dispose?.();
						} catch {
							// Loader cleanup is best-effort in the fake UI.
						}
						resolve(value);
					};
					const loader = factory(tui, theme, undefined, done);
				});
			}
			return await new Promise((resolve) => {
				const component = factory(tui, theme, undefined, resolve);
				for (const ch of "Postgres") component.handleInput(ch);
				component.handleInput("\r");
				component.handleInput("y");
			});
		},
	},
});

await registered.get("answer")("", flowCtx);
assert(customCalls === 2, "loader and Q&A UI were shown");
assert(sent.length === 1, "answers message sent once");
assert(sent[0].msg.customType === "answers", "answer customType set");
assert(sent[0].msg.content.includes("A: Postgres"), "submitted answer included in content");
assert(sent[0].msg.details.answers[0].question === "Which database?", "structured question recorded");
assert(sent[0].msg.details.answers[0].answer === "Postgres", "structured answer recorded");
assert(sent[0].options.triggerTurn === true, "sending answers triggers a turn");
rmSync(flowDir, { recursive: true, force: true });

const notify = [];
await registered.get("answer")("", makeCtx({ mode: "print", ui: { notify: (m, t) => notify.push({ m, t }) } }));
assert(notify.length === 1 && notify[0].t === "error", "non-interactive mode rejected");

console.log("\nALL ANSWER TESTS PASSED");
process.exit(0);
