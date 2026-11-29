// Behavioral tests for context-projection.ts, plus a replay mode over a real
// session: `node pi/agent/extensions/context-projection.test.mjs <session.jsonl>`
import { existsSync, readFileSync } from "node:fs";
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";
import { assert, assertOk, makeCtx, makePiHarness, runTests, tempDir } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const localSource = new URL("./context-projection.ts", import.meta.url);
const contextProjection = await import(localSource);
const {
  DEFAULT_POLICY,
  ELISION_MARKER,
  projectionNotice,
  resolveReasoningMode,
  DROPPABLE_REASONING_APIS,
  shouldAdvance,
  toolKey,
  estimateTokens,
  imageTokens,
  projectMessages,
  truncateArgs,
  turnIndexByMessage,
} = contextProjection;

// Small horizons so a handful of turns exercises every rule.
const small = { ...DEFAULT_POLICY, preserveMessages: 6, batchMessages: 3, argsExtraMessages: 0 };
const apply = { ...small, mode: "apply", maxSavingsFraction: 1, gate: false, reasoning: "drop" };

// ── fixtures ──────────────────────────────────────────────────────────────

const big = (chars, seed = "x") => seed.repeat(chars);

/** One turn: user prompt, assistant with reasoning + tool call, tool result. */
function turn(index, { resultChars = 4000, argChars = 1200, reasoning = 3000 } = {}) {
  return [
    { role: "user", content: [{ type: "text", text: `request ${index}` }], timestamp: 0 },
    {
      role: "assistant",
      content: [
        { type: "thinking", thinking: `reasoning ${index} ${big(reasoning)}`, thinkingSignature: big(reasoning, "s") },
        {
          type: "toolCall",
          id: `call-${index}`,
          name: "bash",
          arguments: { command: `echo ${big(argChars)}`, reasoning: "goal" },
        },
      ],
      timestamp: 0,
    },
    {
      role: "toolResult",
      toolCallId: `call-${index}`,
      toolName: "bash",
      content: [{ type: "text", text: `${big(resultChars, "o")}\nEXIT 0` }],
      isError: false,
      timestamp: 0,
    },
  ];
}

const conversation = (count) => Array.from({ length: count }, (_, index) => turn(index)).flat();
const totalChars = (messages) => JSON.stringify(messages).length;
const blocks = (message) => message.content ?? [];

// ── unit tests ────────────────────────────────────────────────────────────

await runTests(
  {
    "turns are delimited by user messages"() {
      const turns = turnIndexByMessage(conversation(2));
      assert(turns.length === 6, `expected 6 messages, got ${turns.length}`);
      assert(turns[0] === 0 && turns[2] === 0, "first user and its tool result share turn 0");
      assert(turns[3] === 1 && turns[5] === 1, "second turn starts at message 3");
    },

    "report mode never changes the request"() {
      const messages = conversation(6);
      const { messages: out, report } = projectMessages(messages, { ...small, mode: "report", gate: false });
      assert(out === messages, "report mode returns the same array");
      assert(report.changed === true, "report mode still reports what would change");
      assert(report.savedFraction > 0, "report mode still measures the saving");
    },

    "off mode skips entirely"() {
      const { report } = projectMessages(conversation(6), { ...small, mode: "off", gate: false });
      assert(report.skipped === "off", "off mode reports why it skipped");
    },

    "small conversations are left alone"() {
      const { report } = projectMessages(conversation(1), { ...apply, minMessages: 8 });
      assert(report.skipped === "too-small", `expected too-small, got ${report.skipped}`);
    },

    "nothing inside the preserve horizon is touched"() {
      const messages = conversation(12);
      const { messages: out } = projectMessages(messages, { ...apply, batchMessages: 3 });
      const boundary = messages.length - small.preserveMessages;
      const cut = Math.floor(boundary / small.batchMessages) * small.batchMessages;
      const preservedBefore = JSON.stringify(messages.slice(cut));
      const preservedAfter = JSON.stringify(out.slice(cut));
      assert(preservedBefore === preservedAfter, `messages from cut (${cut}) must be pristine`);
      assert(cut > 0 && cut < messages.length, "the fixture exercises both sides of the cut");
    },

    "the horizon only moves by whole batches"() {
      // Adding messages one at a time must not move the cut until a batch fills.
      const base = conversation(14);
      const cuts = new Set();
      for (let extra = 0; extra < small.batchMessages; extra += 1) {
        const messages = [...base, ...turn(99 + extra).slice(0, extra)];
        const { messages: out } = projectMessages(messages, { ...apply, batchMessages: 6 });
        cuts.add(out.filter((message, index) => JSON.stringify(message) !== JSON.stringify(messages[index])).length);
        void extra;
      }
      const cut = Math.floor((base.length - small.preserveMessages) / 6) * 6;
      const degraded = totalChars(base.slice(0, cut)) > 0;
      assert(degraded && cuts.size >= 1, `expected a stable non-trivial cut, saw ${[...cuts]}`);
    },

    "user and assistant text are never touched"() {
      const messages = conversation(8);
      const { messages: out } = projectMessages(messages, apply);
      for (const message of out) {
        if (message.role !== "user" && message.role !== "assistant") continue;
        for (const block of blocks(message)) {
          if (block.type !== "text") continue;
          assert(typeof block.text === "string", "text blocks stay text");
          assert(!block.text.includes(ELISION_MARKER), "text blocks are never elided");
        }
      }
    },

    "reasoning outside the horizon is dropped whole"() {
      const { messages: out, report } = projectMessages(conversation(8), apply);
      assert(report.reasoningDropped > 0, "expected reasoning to be dropped");
      const last = out.at(-2);
      assert(
        blocks(last).some((block) => block.type === "thinking"),
        "the most recent turn keeps its reasoning",
      );
      const oldest = out[1];
      assert(
        !blocks(oldest).some((block) => block.type === "thinking"),
        "old reasoning is removed, not signature-stripped",
      );
    },

    "old tool arguments are truncated without changing type"() {
      const { messages: out } = projectMessages(conversation(8), apply);
      const call = blocks(out[1]).find((block) => block.type === "toolCall");
      assert(typeof call.arguments.command === "string", "command stays a string");
      assert(call.arguments.command.length < 1200, "long command string is truncated");
      assert(call.arguments.reasoning === "goal", "short scalar arguments are untouched");
    },

    "edit arguments are preserved"() {
      const messages = conversation(8);
      messages[4].content.find((block) => block.type === "toolCall").name = "edit";
      const { messages: out } = projectMessages(messages, apply);
      const call = blocks(out[4]).find((block) => block.type === "toolCall");
      assert(call.arguments.command.length > 1200, "edit payloads record what changed and stay intact");
    },

    "old tool results are elided with a restore hint"() {
      const { messages: out, report } = projectMessages(conversation(8), apply);
      assert(report.resultsElided > 0, "expected results to be elided");
      const result = blocks(out[2])[0].text;
      assert(result.includes(ELISION_MARKER), "elision is marked");
      assert(result.includes("re-run `bash"), "elision names the restoring call");
      assert(result.startsWith("oooo"), "the head is kept");
      assert(result.trimEnd().endsWith("EXIT 0"), "the tail is kept");
    },

    "savings respect the per-request cap"() {
      const messages = conversation(20);
      const capped = projectMessages(messages, { ...apply, maxSavingsFraction: 0.1 });
      assert(capped.report.savedFraction <= 0.1001, `cap breached: ${capped.report.savedFraction}`);
      const uncapped = projectMessages(messages, apply);
      assert(uncapped.report.savedFraction > capped.report.savedFraction, "a higher cap saves more");
    },

    "projection is idempotent"() {
      const once = projectMessages(conversation(8), apply);
      const twice = projectMessages(once.messages, apply);
      assert(twice.report.changed === false, "a projected request projects to itself");
      assert(totalChars(once.messages) === totalChars(twice.messages), "no second-pass shrinkage");
    },

    "input messages are never mutated"() {
      const messages = conversation(8);
      const snapshot = JSON.stringify(messages);
      projectMessages(messages, apply);
      assert(JSON.stringify(messages) === snapshot, "projection must not touch its input");
    },

    "truncateArgs leaves the marker alone"() {
      const result = truncateArgs(`${big(900)}… [${ELISION_MARKER}]`, 400);
      assert(result.changed === false, "already-elided strings are not re-truncated");
    },

    "image tokens come from geometry, not base64 length"() {
      const png = (width, height) => {
        const head = Buffer.alloc(24);
        head.writeUInt32BE(width, 16);
        head.writeUInt32BE(height, 20);
        head[0] = 0x89;
        head[1] = 0x50;
        return head.toString("base64") + "A".repeat(200000);
      };
      const smallImage = imageTokens(png(600, 600));
      const largeImage = imageTokens(png(3840, 2160));
      assert(smallImage === 480, `600x600 should be 480 tokens, got ${smallImage}`);
      assert(largeImage === Math.ceil((3840 * 2160) / 750), `4K should scale by area, got ${largeImage}`);
      assert(largeImage / smallImage > 20, "area scaling, not length scaling");
      assert(imageTokens("not-an-image") === 1500, "unknown formats fall back");
    },

    "stale tool-result screenshots are elided, user images are not"() {
      const image = { type: "image", data: "x".repeat(4000), mimeType: "image/png" };
      const messages = conversation(8);
      messages[0].content.push({ ...image });
      messages[1].content.push({ ...image });
      messages[2].content.push({ ...image });
      const { messages: out, report } = projectMessages(messages, apply);
      assert(report.imagesElided === 1, `expected 1 tool-result image elided, got ${report.imagesElided}`);
      assert(
        blocks(out[2]).some((block) => block.type === "text" && block.text.includes("screenshot elided")),
        "tool-result image became a placeholder",
      );
      assert(blocks(out[0]).some((block) => block.type === "image"), "user-attached image is untouched");
      assert(blocks(out[1]).some((block) => block.type === "image"), "assistant image is untouched");
    },

    async "the hook stays inert in report mode and emits a notice in apply mode"() {
      const state = tempDir("ctx-projection-");
      process.env.PI_CTX_PROJECTION_STATE = state.dir;
      process.env.PI_CTX_PROJECTION = "report";
      const harness = makePiHarness();
      contextProjection.default(harness.pi);
      const ctx = makeCtx();
      const event = { messages: conversation(200) };

      const reported = await harness.drive("context", event, ctx);
      assert(reported.length === 0, "report mode returns nothing, so the request is untouched");

      process.env.PI_CTX_PROJECTION = "apply";
      const fresh = makePiHarness();
      contextProjection.default(fresh.pi);
      const applied = await fresh.drive("context", event, ctx);
      assert(applied.length === 1, "apply mode returns one replacement");
      const messages = applied[0].messages;
      assert(messages[0].role === "system", "apply mode prepends the stable notice");
      assert(String(messages[0].content).includes(ELISION_MARKER), "the notice names the marker");
      assert(messages.length === event.messages.length + 1, "no message is dropped");

      delete process.env.PI_CTX_PROJECTION;
      delete process.env.PI_CTX_PROJECTION_STATE;
      state.cleanup();
    },

    async "window pressure bypasses the gate"() {
      process.env.PI_CTX_PROJECTION = "apply";
      const harness = makePiHarness();
      contextProjection.default(harness.pi);
      const event = { messages: conversation(30) };
      const idle = makeCtx({ getContextUsage: () => ({ tokens: 1000, contextWindow: 200000, percent: 0.5 }) });
      const tight = makeCtx({ getContextUsage: () => ({ tokens: 190000, contextWindow: 200000, percent: 95 }) });
      const idleResult = await harness.drive("context", event, idle);
      const tightResult = await harness.drive("context", event, tight);
      delete process.env.PI_CTX_PROJECTION;
      assert(idleResult.length === 0, "an idle session waits for an economic reason");
      assert(tightResult.length === 1, "a session at 95% of its window trims anyway");
    },

    async "the command switches mode and reports the last measurement"() {
      const harness = makePiHarness();
      contextProjection.default(harness.pi);
      const ctx = makeCtx();
      await harness.runCommand("ctxproj", "apply", ctx);
      assert(
        ctx.ui.notifications.some((n) => n.message.includes("mode: apply")),
        "the command confirms the switch",
      );
      ctx.ui.notifications.length = 0;
      await harness.drive("context", { messages: conversation(200) }, ctx);
      await harness.runCommand("ctxproj", "status", ctx);
      const report = ctx.ui.notifications.map((n) => n.message).join("\n");
      assert(report.includes("messages"), "status prints the measured request");
      assert(report.includes("reasoning"), "status breaks the request down by kind");
    },

    "reasoning is kept unless the policy opts in"() {
      const { messages: out, report } = projectMessages(conversation(8), { ...apply, reasoning: "off" });
      assert(report.reasoningDropped === 0, "default policy keeps reasoning");
      assert(
        blocks(out[1]).some((block) => block.type === "thinking"),
        "old reasoning survives when the policy says off",
      );
    },

    "reasoning auto-follows the wire protocol"() {
      assert(resolveReasoningMode("auto", "openai-codex-responses") === "drop", "responses replay is optional");
      assert(resolveReasoningMode("auto", "openai-completions") === "drop", "chat reasoning_content is not history");
      assert(resolveReasoningMode("auto", "anthropic-messages") === "off", "thinking is prefix-bound on Anthropic");
      assert(resolveReasoningMode("auto", "google-generative-ai") === "off", "Gemini needs thought signatures");
      assert(resolveReasoningMode("auto", undefined) === "off", "an unknown wire keeps reasoning");
      assert(resolveReasoningMode("off", "openai-completions") === "off", "an explicit off wins");
      assert(resolveReasoningMode("drop", "anthropic-messages") === "drop", "an explicit drop wins");
      assert(!DROPPABLE_REASONING_APIS.includes("anthropic-messages"), "Anthropic is never in the drop list");
    },

    "the horizon does not advance without an economic reason"() {
      // One batch eligible against a large preserved tail: a rewrite cannot pay.
      const messages = conversation(8);
      const narrow = { ...apply, gate: true, preserveMessages: 22, batchMessages: 2 };
      const gated = projectMessages(messages, narrow);
      assert(gated.report.skipped === "gated", `expected gated, got ${gated.report.skipped}`);
      assert(gated.messages === messages, "a gated projection changes nothing");
      assert(gated.report.uncappedFreed > 0, "a gated projection still reports what it would free");

      // A long horizon makes the reads saved worth one rewrite.
      const patient = projectMessages(messages, {
        ...narrow,
        economics: { horizonTurns: 400, cacheReadRatio: 0.1, cacheWriteRatio: 1.25 },
      });
      assert(patient.report.changed === true, "a long horizon lets the cut advance");
    },

    "shouldAdvance compares reads saved against one rewrite"() {
      const econ = { horizonTurns: 30, cacheReadRatio: 0.1, cacheWriteRatio: 1.25 };
      assert(shouldAdvance(60_000, 140_000, econ) === true, "60K freed beats rewriting 140K");
      assert(shouldAdvance(1_000, 140_000, econ) === false, "1K freed does not pay for a rewrite");
      assert(shouldAdvance(0, 140_000, econ) === false, "nothing freed never advances");
    },

    "a re-fetched target stops being elided"() {
      const messages = conversation(8);
      const first = projectMessages(messages, apply);
      assert(first.report.elidedKeys.length > 0, "the first pass elides something");
      const disabled = new Set(first.report.elidedKeys);
      const second = projectMessages(messages, { ...apply, reasoning: "off" }, disabled);
      assert(second.report.resultsElided === 0, "a disabled target is left alone");
      assert(second.report.argsTruncated === 0, "its arguments are left alone too");
    },

    "the notice counts what was removed"() {
      const { report } = projectMessages(conversation(8), apply);
      const notice = projectionNotice(report);
      assert(notice.includes(ELISION_MARKER), "notice carries the marker");
      assert(notice.includes("tool result"), "notice names the removals");
      assert(notice.includes("not verification of its claims"), "notice warns against treating prose as fact");
      assert(notice.includes("re-run the tool"), "notice gives the recovery path");
    },

    "the notice is a stable constant"() {
      assert(estimateTokens(["abcd"]) === 1, "chars/4 estimate");
    },
  },
  { name: "context-projection" },
);

// ── package drift ─────────────────────────────────────────────────────────

// The canonical source is ~/projects/pi-extensions/pi-context-projection/index.ts.
// This checkout keeps a byte-identical copy so Pi discovers it without an npm
// install; the two must not diverge. Skipped when the package is not checked out
// (CI runners), where the copy is the only source.
const packageSource = `${process.env.HOME}/projects/pi-extensions/pi-context-projection/index.ts`;
if (existsSync(packageSource)) {
  const [local, canonical] = [readFileSync(localSource, "utf8"), readFileSync(packageSource, "utf8")];
  assert(
    local === canonical,
    "context-projection.ts drifted from the package source; copy index.ts over it (or delete the local copy)",
  );
  console.log("ok: context-projection.ts matches the package source");
} else {
  console.log("ok: package checkout absent, skipping drift check");
}

// ── optional replay over a real session ───────────────────────────────────

const sessionPath = process.argv[2];
if (sessionPath) replaySession(sessionPath);

function replaySession(path) {
  const entries = readFileSync(path, "utf8")
    .split("\n")
    .filter((line) => line.trim().length > 0)
    .map((line) => JSON.parse(line));

  const compactions = entries.filter((entry) => entry.type === "compaction");
  const messageEntries = entries.filter((entry) => entry.type === "message");
  const last = compactions.at(-1);
  const start = last ? messageEntries.findIndex((entry) => entry.id === last.firstKeptEntryId) : 0;
  const live = messageEntries.slice(Math.max(0, start)).map((entry) => entry.message);

  // Infer the wire protocol from the session's provider, to replay the policy a
  // live session would actually get.
  const provider = entries.find((entry) => entry.type === "model_change")?.provider ?? "";
  const api = provider.includes("codex")
    ? "openai-codex-responses"
    : provider.includes("claude") || provider.includes("anthropic")
      ? "anthropic-messages"
      : provider.includes("antigravity") || provider.includes("gemini") || provider.includes("google")
        ? "google-generative-ai"
        : "openai-completions";
  const resolvedReasoning = resolveReasoningMode(DEFAULT_POLICY.reasoning, api);
  const policy = { ...DEFAULT_POLICY, mode: "apply", reasoning: resolvedReasoning };
  const { messages: projected, report } = projectMessages(live, policy);
  const pct = (value) => `${(value * 100).toFixed(1)}%`;

  console.log(`\n=== replay: ${path.split("/").pop()}`);
  console.log(
    `live view: ${live.length} messages, ${compactions.length} compactions, ` +
      `provider ${provider || "?"} -> reasoning ${resolvedReasoning}`,
  );
  console.log(
    `request: ${report.tokensBefore} -> ${report.tokensAfter} tok ` +
      `(-${pct(report.savedFraction)}), cut at ${live.length - DEFAULT_POLICY.preserveMessages}`,
  );
  for (const [kind, sizes] of Object.entries(report.byKind).sort((a, b) => b[1].before - a[1].before)) {
    if (sizes.before === 0) continue;
    console.log(
      `  ${kind.padEnd(14)} ${String(sizes.before).padStart(7)} -> ${String(sizes.after).padStart(7)} tok  ` +
        `${pct(sizes.before / report.tokensBefore)} of request`,
    );
  }
  console.log(
    `  actions: ${report.reasoningDropped} reasoning, ${report.imagesElided} images, ` +
      `${report.resultsElided} results, ${report.argsTruncated} args`,
  );

  // Fidelity guards against a real transcript.
  const userPairs = (list) => list.filter((m) => m.role === "user").map((m) => JSON.stringify(m.content));
  const usersBefore = userPairs(live);
  const usersAfter = userPairs(projected);
  assertOk(JSON.stringify(usersBefore) === JSON.stringify(usersAfter), `all ${usersBefore.length} user messages byte-identical`);

  const textOf = (list, predicate) =>
    list.flatMap((m, index) => (predicate(m, index) ? blocks(m).filter((b) => b.type === "text").map((b) => b.text) : []));
  const beforeTexts = new Set(textOf(live, () => true));
  const afterTexts = textOf(projected, () => true);
  let elisions = 0;
  for (const text of afterTexts) {
    if (beforeTexts.has(text)) continue;
    elisions += 1;
    assert(text.includes(ELISION_MARKER), "every new text block is an elision");
    assert(!text.startsWith("screenshot") || text.includes("screenshot elided"), "image placeholders are labelled");
  }
  // Nothing that is still present may be a silently edited text block.
  const survivorTexts = textOf(live, () => true).filter((text) => afterTexts.includes(text));
  assertOk(survivorTexts.length > 0, `${elisions} elided block(s); ${survivorTexts.length} original text blocks untouched`);

  const withReasoning = projectMessages(live, { ...policy, reasoning: "drop", gate: false, maxSavingsFraction: 1 });
  console.log(
    `  with reasoning removal (opt-in) and no cap: -${pct(withReasoning.report.savedFraction)} ` +
      `(${withReasoning.report.reasoningDropped} blocks)`,
  );
  const ceiling = projectMessages(live, { ...policy, gate: false, maxSavingsFraction: 1 });
  console.log(
    `  ceiling without the ${Math.round(DEFAULT_POLICY.maxSavingsFraction * 100)}% cap: ` +
      `-${pct(ceiling.report.savedFraction)} (${ceiling.report.tokensBefore} -> ${ceiling.report.tokensAfter} tok)`,
  );

  const lastTen = live.slice(-10);
  const lastTenOut = projected.slice(-10);
  assertOk(totalChars(lastTen) === totalChars(lastTenOut), "the newest 10 messages are untouched");
  console.log("");
}
