// Behavioral tests for cache-guard.ts.
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";
import { assert, makeCtx, makePiHarness, runTests } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const { default: cacheGuard } = await import(new URL("./cache-guard.ts", import.meta.url));

const MODEL = {
  provider: "opencode-go",
  id: "deepseek-v4.1-flash",
  cost: { input: 0.15, output: 0.6, cacheRead: 0.003, cacheWrite: 0 },
};

function setup(tokens = 500_000, model = MODEL) {
  const { pi, drive } = makePiHarness();
  cacheGuard(pi);
  const ctx = makeCtx({
    model,
    getContextUsage: () => ({ tokens, contextWindow: 1_000_000, percent: (tokens ?? 0) / 10_000 }),
  });
  return { drive, ctx };
}

function branchWithAssistant(timestamp) {
  return [{ type: "message", message: { role: "assistant", timestamp } }];
}

await runTests(
  {
    "model switch warns above threshold and ignores first selection or small context": async () => {
      const { drive, ctx } = setup(500_000);
      await drive("model_select", {
        model: MODEL,
        previousModel: { provider: "openai-codex", id: "gpt-6-luna" },
        source: "set",
      }, ctx);
      assert(ctx.ui.notifications.length === 1, "model switch did not warn");
      assert(ctx.ui.notifications[0].message.includes("will miss the prompt cache"), "warning text wrong");
      assert(ctx.ui.notifications[0].message.includes("500K"), "warning omitted token count");

      const first = setup(500_000);
      await first.drive("model_select", { model: MODEL, previousModel: undefined, source: "set" }, first.ctx);
      assert(first.ctx.ui.notifications.length === 0, "first model selection warned");

      const small = setup(5_000);
      await small.drive("model_select", {
        model: MODEL,
        previousModel: { provider: "openai-codex", id: "gpt-6-luna" },
        source: "set",
      }, small.ctx);
      assert(small.ctx.ui.notifications.length === 0, "small context model switch warned");
    },

    "thinking change warns only on a real change": async () => {
      const { drive, ctx } = setup(500_000);
      await drive("thinking_level_select", { level: "high", previousLevel: "medium" }, ctx);
      assert(ctx.ui.notifications.length === 1, "thinking change did not warn");
      assert(ctx.ui.notifications[0].message.includes("Thinking level medium -> high"), "thinking warning text wrong");
      await drive("thinking_level_select", { level: "high", previousLevel: "high" }, ctx);
      assert(ctx.ui.notifications.length === 1, "same thinking level warned");
      await drive("thinking_level_select", { level: "high", previousLevel: undefined }, ctx);
      assert(ctx.ui.notifications.length === 1, "initial thinking level warned");
    },

    "before_agent_start warns when tools or system prompt change": async () => {
      const { drive, ctx } = setup(500_000);
      const first = { systemPrompt: "prompt A", systemPromptOptions: { selectedTools: ["bash", "read"] } };
      await drive("before_agent_start", first, ctx);
      assert(ctx.ui.notifications.length === 0, "first request warned");
      await drive("before_agent_start", first, ctx);
      assert(ctx.ui.notifications.length === 0, "unchanged request warned");

      await drive("before_agent_start", {
        systemPrompt: "prompt A",
        systemPromptOptions: { selectedTools: ["bash", "read", "web_search"] },
      }, ctx);
      assert(ctx.ui.notifications.length === 1, "tool change did not warn");
      assert(ctx.ui.notifications[0].message.includes("active tools changed"), "tool warning text wrong");

      await drive("before_agent_start", {
        systemPrompt: "prompt B",
        systemPromptOptions: { selectedTools: ["bash", "read", "web_search"] },
      }, ctx);
      assert(ctx.ui.notifications.length === 2, "system prompt change did not warn");
      assert(ctx.ui.notifications[1].message.includes("system prompt changed"), "system warning text wrong");
    },

    "idle input warns after the idle threshold and skips extension prompts": async () => {
      const { drive, ctx } = setup(500_000);
      const old = Date.now() - 20 * 60_000;
      ctx.sessionManager.getBranch = () => branchWithAssistant(old);
      await drive("session_start", { reason: "resume" }, ctx);
      await drive("input", { text: "continue", source: "interactive" }, ctx);
      assert(ctx.ui.notifications.length === 1, "idle input did not warn");
      assert(ctx.ui.notifications[0].message.includes("likely cold"), "idle warning text wrong");
      assert(ctx.ui.notifications[0].message.includes("20m"), "idle warning omitted minutes");

      const fresh = setup(500_000);
      fresh.ctx.sessionManager.getBranch = () => branchWithAssistant(Date.now() - 60_000);
      await fresh.drive("session_start", { reason: "resume" }, fresh.ctx);
      await fresh.drive("input", { text: "continue", source: "interactive" }, fresh.ctx);
      assert(fresh.ctx.ui.notifications.length === 0, "short idle warned");

      const ext = setup(500_000);
      ext.ctx.sessionManager.getBranch = () => branchWithAssistant(old);
      await ext.drive("session_start", { reason: "resume" }, ext.ctx);
      await ext.drive("input", { text: "Continue autonomously", source: "extension" }, ext.ctx);
      assert(ext.ctx.ui.notifications.length === 0, "extension prompt warned");
    },

    "compaction reports its fresh re-read cost": async () => {
      const { drive, ctx } = setup(100_000);
      await drive("session_before_compact", { preparation: { tokensBefore: 200_000 } }, ctx);
      assert(ctx.ui.notifications.length === 1, "compaction did not notify");
      assert(ctx.ui.notifications[0].type === "info", "compaction notice should be info");
      assert(ctx.ui.notifications[0].message.includes("200K"), "compaction notice omitted token count");

      const small = setup(100_000);
      await small.drive("session_before_compact", { preparation: { tokensBefore: 5_000 } }, small.ctx);
      assert(small.ctx.ui.notifications.length === 0, "small compaction notified");
    },

    "cache warming override forces warm above threshold only when pi stopped": async () => {
      const event = { warmCost: 0.001, missCost: 0.05, continuationProbability: 0.15, action: "stop" };
      const { drive, ctx } = setup(500_000);
      const out = await drive("cache_warming_decision", event, ctx);
      assert(out[0]?.action === "warm", "did not force warm above threshold");

      const piWarm = await drive("cache_warming_decision", { ...event, action: "warm" }, ctx);
      assert(piWarm.length === 0, "overrode pi's own warm decision");

      const small = setup(50_000);
      const smallOut = await small.drive("cache_warming_decision", event, small.ctx);
      assert(smallOut.length === 0, "forced warm below threshold");

      const previous = process.env.PI_CACHE_GUARD_WARM;
      try {
        process.env.PI_CACHE_GUARD_WARM = "0";
        const off = await drive("cache_warming_decision", event, ctx);
        assert(off.length === 0, "PI_CACHE_GUARD_WARM=0 still forced warm");
      } finally {
        if (previous === undefined) delete process.env.PI_CACHE_GUARD_WARM;
        else process.env.PI_CACHE_GUARD_WARM = previous;
      }
    },

    "PI_CACHE_GUARD_DISABLE=1 silences warnings": async () => {
      const previous = process.env.PI_CACHE_GUARD_DISABLE;
      try {
        process.env.PI_CACHE_GUARD_DISABLE = "1";
        const { drive, ctx } = setup(500_000);
        await drive("model_select", {
          model: MODEL,
          previousModel: { provider: "openai-codex", id: "gpt-6-luna" },
          source: "set",
        }, ctx);
        assert(ctx.ui.notifications.length === 0, "disabled cache-guard still warned");
      } finally {
        if (previous === undefined) delete process.env.PI_CACHE_GUARD_DISABLE;
        else process.env.PI_CACHE_GUARD_DISABLE = previous;
      }
    },
  },
  { name: "cache-guard" },
);
