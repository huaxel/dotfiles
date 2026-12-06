// Behavioral tests for restart.ts pure helpers. Run: node pi/agent/extensions/restart.test.mjs
import { makePiHarness, assert } from "./pi-test-harness.mjs";
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";

registerHooks({ resolve });

const {
  default: restart,
  extractHandoffText,
  hasNativeCodexCheckpoint,
} = await import(new URL("./restart.ts", import.meta.url));
const { initTheme } = await import("@earendil-works/pi-coding-agent");
initTheme();

assert(hasNativeCodexCheckpoint([{ type: "compaction", details: { kind: "openai-codex-native-compaction" } }]), "native checkpoint detected");
assert(!hasNativeCodexCheckpoint([{ type: "compaction", details: { kind: "text-summary" } }]), "text summary is not treated as native checkpoint");

assert(
  extractHandoffText({
    stopReason: "stop",
    content: [
      { type: "thinking", text: "internal" },
      { type: "text", text: "  Context  " },
      { type: "text", text: "Task" },
    ],
  }) === "Context  \nTask",
  "joins and trims text blocks while ignoring thinking",
);
assert(
  extractHandoffText({ stopReason: "stop", content: [{ type: "text", text: "   " }] }) === null,
  "blank completion is rejected",
);
assert(
  extractHandoffText({ stopReason: "aborted", content: [{ type: "text", text: "partial" }] }) === null,
  "aborted completion remains cancellation",
);
assert(
  extractHandoffText({ stopReason: "error", content: [{ type: "text", text: "partial" }] }) === null,
  "errored completion is never used as context",
);
assert(
  extractHandoffText({ stopReason: "stop", content: [{ type: "toolCall" }] }) === null,
  "non-text completion is rejected",
);

function makeHarness({ completion, review = (draft) => draft, editorText = "", nativeCheckpoint = false, confirmChoice = true, modelAfterIdle } = {}) {
  const harness = makePiHarness();
  const notifications = [];
  const completeOptions = [];
  const completeContexts = [];
  const completeModels = [];
  const confirmMessages = [];
  const sent = [];
  const statuses = [];
  const reviewed = [];
  const parentSessions = [];
  const sendOptions = [];
  let confirmCount = 0;
  let editor = editorText;

  const branch = [
    {
      id: "entry-1",
      type: "message",
      message: {
        role: "user",
        content: [{ type: "text", text: "Continue the task" }],
        timestamp: Date.now(),
      },
    },
    {
      id: "entry-2",
      parentId: "entry-1",
      type: "message",
      message: {
        role: "assistant",
        content: [
          { type: "thinking", thinking: "private reasoning" },
          { type: "text", text: "Public conclusion" },
        ],
        timestamp: Date.now(),
      },
    },
  ];
  if (nativeCheckpoint) {
    branch.push({
      id: "compaction-1",
      parentId: "entry-2",
      type: "compaction",
      summary: "OpenAI Codex native checkpoint",
      firstKeptEntryId: "entry-2",
      tokensBefore: 100,
      details: { kind: "openai-codex-native-compaction" },
    });
  }
  const ctx = {
    mode: "tui",
    model: { provider: "test", id: "model" },
    isIdle: () => !modelAfterIdle,
    waitForIdle: async () => { if (modelAfterIdle) ctx.model = modelAfterIdle; },
    sessionManager: {
      getBranch: () => branch,
      getLeafId: () => "entry-2",
      getSessionFile: () => "/tmp/restart-session.jsonl",
      getSessionId: () => "restart-test",
    },
    modelRegistry: {
      complete: (model, context, options) => {
        completeModels.push(model);
        completeContexts.push(context);
        completeOptions.push(options);
        if (completion) return completion();
        return Promise.resolve({ stopReason: "stop", content: [{ type: "text", text: "## Task\nContinue" }] });
      },
    },
    ui: {
      notify: (message, type) => notifications.push({ message, type }),
      confirm: async (_title, message) => {
        confirmMessages.push(message);
        const choice = Array.isArray(confirmChoice) ? confirmChoice[confirmCount] : confirmChoice;
        confirmCount += 1;
        return choice;
      },
      getEditorText: () => editor,
      setEditorText: (text) => { editor = text; },
      setStatus: (id, text) => statuses.push({ id, text }),
      editor: async (_title, draft) => {
        reviewed.push(draft);
        return review(draft);
      },
      custom: async (factory) => {
        let component;
        const result = await new Promise((resolve) => {
          component = factory({ requestRender: () => {} }, { fg: (_color, text) => text }, {}, resolve);
        });
        component?.dispose?.();
        return result;
      },
    },
    newSession: async (options) => {
      parentSessions.push(options.parentSession);
      await options.withSession({ sendUserMessage: async (message, options) => {
        sent.push(message);
        sendOptions.push(options);
      } });
      return { cancelled: false };
    },
  };

  // Install restart onto the shared harness mock (pi.on/registerCommand/
  // registerShortcut/sendUserMessage) instead of duplicating the mock.
  restart(harness.pi);
  return {
    ctx,
    commands: harness.commands,
    shortcuts: harness.shortcuts,
    events: harness.handlers,
    drive: harness.drive,
    notifications,
    completeOptions,
    completeContexts,
    completeModels,
    confirmMessages,
    sent,
    statuses,
    getEditor: () => editor,
    reviewed,
    parentSessions,
    sendOptions,
    propose: (handoff, signal) => harness.tools.get("propose_restart").execute("call-1", { handoff }, signal, undefined, ctx),
    getConfirmCount: () => confirmCount,
  };
}

{
  const nextModel = { provider: "new-provider", id: "new-model" };
  const h = makeHarness({ modelAfterIdle: nextModel });
  await h.commands.get("restart")("keep going", h.ctx);
  assert(h.sent[0] === "## Task\nContinue", "generated handoff is sent to the replacement session");
  assert(h.completeOptions[0].signal instanceof AbortSignal, "completion receives cancellation signal");
  assert(!("apiKey" in h.completeOptions[0]), "completion uses registry-managed authentication");
  assert(h.completeOptions[0].maxTokens === 2048, "handoff completion has a bounded output budget");
  assert(h.completeModels[0] === nextModel, "handoff uses the model selected after the run settles");
  assert(h.confirmMessages[0].includes("new-provider"), "consent names the model provider used for generation");
  const handoffInput = h.completeContexts[0].messages[0].content[0].text;
  assert(handoffInput.includes("<conversation-history>"), "handoff history has an explicit boundary");
  assert(handoffInput.includes("<goal>\nkeep going\n</goal>"), "handoff goal has an explicit boundary");
  assert(!handoffInput.includes("private reasoning"), "private reasoning is excluded from handoff input");
  assert(handoffInput.includes("Public conclusion"), "public assistant conclusion is preserved");
}

{
  const h = makeHarness({ confirmChoice: false });
  await h.commands.get("restart")("", h.ctx);
  assert(h.getConfirmCount() === 1, "history sharing requires explicit confirmation");
  assert(h.completeContexts.length === 0 && h.sent.length === 0, "declining history sharing sends nothing to the provider or new session");
}

{
  const h = makeHarness({ nativeCheckpoint: true, confirmChoice: false });
  await h.commands.get("restart")("", h.ctx);
  assert(h.getConfirmCount() === 1, "declined history sharing stops before native checkpoint confirmation");
  assert(h.completeContexts.length === 0, "cancelled native restart does not generate a lossy handoff");
}

{
  const h = makeHarness({ nativeCheckpoint: true, confirmChoice: [true, false] });
  await h.commands.get("restart")("", h.ctx);
  assert(h.getConfirmCount() === 2, "history consent is accepted before native checkpoint can be declined");
  assert(h.completeContexts.length === 0, "declining lossy native handoff never sends history to the provider");
}

{
  const h = makeHarness({ nativeCheckpoint: true, confirmChoice: true, completion: async () => ({ stopReason: "stop", content: [{ type: "text", text: "## Task\nContinue" }] }) });
  await h.commands.get("restart")("", h.ctx);
  assert(h.getConfirmCount() === 2, "history and native checkpoint confirmations precede handoff");
  assert(h.notifications.some((notification) => notification.message.includes("lossy textual handoff")), "lossy native restart is disclosed");
}

{
  const h = makeHarness({ completion: async () => ({ stopReason: "stop", content: [] }) });
  await h.commands.get("restart")("", h.ctx);
  assert(h.notifications.at(-1)?.type === "error", "empty completion is reported as an error");
}

{
  const h = makeHarness({ completion: async () => ({ stopReason: "error", content: [{ type: "text", text: "partial" }], errorMessage: "rate limited" }) });
  await h.commands.get("restart")("", h.ctx);
  assert(h.sent.length === 0, "errored completion never seeds a new session");
  assert(h.notifications.at(-1)?.type === "error", "errored completion is reported as an error");
  assert(h.notifications.at(-1)?.message.includes("rate limited"), "provider error message is surfaced");
}

{
  const h = makeHarness({ completion: () => { throw new Error("sync failure"); } });
  await h.commands.get("restart")("", h.ctx);
  assert(h.notifications.at(-1)?.message.includes("sync failure"), "synchronous completion failure is reported");
}

{
  const h = makeHarness({ nativeCheckpoint: true, review: (draft) => `${draft} (reviewed)` });
  await h.propose("  Continue with the next task.  ");
  assert(h.sent.length === 0 && h.reviewed.length === 0, "model cannot switch sessions or open review");
  assert(h.statuses.at(-1)?.text === "Handoff staged — /restart --staged", "draft is advertised passively");
  await h.commands.get("restart")("--staged", h.ctx);
  assert(h.reviewed[0] === "Continue with the next task.", "editor shows the staged handoff");
  assert(h.sent[0] === "Continue with the next task. (reviewed)", "only the reviewed text seeds the replacement");
  assert(h.parentSessions[0] === h.ctx.sessionManager.getSessionFile(), "new session keeps the parent link");
  assert(h.sendOptions[0]?.expandPromptTemplates === false, "handoff is sent as literal text, not an extension command");
  assert(h.getConfirmCount() === 0 && h.completeContexts.length === 0, "staged path does not send old history to a summarizer");
}

{
  const h = makeHarness({ review: () => undefined });
  await h.propose("Draft");
  await h.commands.get("restart")("--staged", h.ctx);
  assert(h.sent.length === 0 && h.completeContexts.length === 0, "cancelled review starts nothing");
}

for (const [event, data] of [["message_start", { message: { role: "user" } }], ["session_tree", {}], ["session_shutdown", {}]]) {
  const h = makeHarness();
  await h.propose("Draft");
  await h.drive(event, data, h.ctx);
  await h.commands.get("restart")("--staged", h.ctx);
  assert(h.sent.length === 0 && h.reviewed.length === 0 && h.completeContexts.length === 0, `${event} invalidates the draft without falling back`);
}

{
  const h = makeHarness();
  await h.drive("agent_settled", {}, h.ctx);
  assert(h.statuses.length === 0, "settling a turn no longer triggers a threshold warning");
  await h.drive("session_compact_failed", { aborted: true }, h.ctx);
  assert(h.statuses.length === 0, "aborting compaction does not prompt restart");
  await h.drive("session_compact_failed", { aborted: false }, h.ctx);
  assert(h.statuses.at(-1)?.text === "Compaction failed — /restart available", "actual failure shows a passive escape hatch");
  await h.drive("session_compact", {}, h.ctx);
  assert(h.statuses.at(-1)?.text === undefined, "successful compaction clears the failure status");
}

{
  const h = makeHarness();
  await h.shortcuts.get("ctrl+shift+r")(h.ctx);
  assert(h.getEditor() === "/restart", "shortcut prepares restart in an empty editor");
}

{
  const h = makeHarness({ editorText: "unfinished draft" });
  await h.shortcuts.get("ctrl+shift+r")(h.ctx);
  assert(h.getEditor() === "unfinished draft", "shortcut preserves an existing draft");
  assert(h.notifications.at(-1)?.type === "warning", "shortcut warns before preserving the draft");
}

console.log("restart helper and command tests passed");
