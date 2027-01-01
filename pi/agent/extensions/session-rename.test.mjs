// Behavioral tests for session-rename.ts.
import { registerHooks } from "node:module";
import { resolve } from "./pi-resolve-hook.mjs";
import { assert, makeCtx, makePiHarness, runTests } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const {
  default: sessionRename,
  buildRenamePrompt,
  collectRenameContext,
  sanitizeSessionName,
  MAX_SESSION_NAME_LENGTH,
  defaultRexWindowLabel,
  isDefaultRexWindowLabel,
} = await import(new URL("./session-rename.ts", import.meta.url));

const MODEL = { provider: "test", id: "session-model" };
const originalRexBlock = process.env.REX_BLOCK;
delete process.env.REX_BLOCK;

function msg(role, text) {
  return { role, content: [{ type: "text", text }] };
}

function setup({ messages = [], name, reply = "debug-nix-build", model = MODEL, respond } = {}) {
  const h = makePiHarness();
  let currentName = name;
  h.pi.setSessionName = (next) => {
    currentName = next;
  };
  h.pi.getSessionName = () => currentName;
  sessionRename(h.pi);

  const calls = [];
  const ctx = makeCtx({
    model,
    sessionManager: {
      getSessionId: () => "test-session",
      getSessionFile: () => "/tmp/test-session.jsonl",
      buildSessionContext: () => ({ messages }),
      getBranch: () => [],
    },
    modelRegistry: {
      // Pi streams an unrouted virtual model through complete() and fails, so the
      // extension must go through streamSimple(), which routes it first.
      complete: async () => {
        throw new Error(`Virtual model ${model.provider}/${model.id} must be routed before streaming`);
      },
      streamSimple: (requestModel, context, options) => {
        calls.push({ model: requestModel, context, options });
        return {
          result: async () =>
            respond
              ? respond(requestModel, context, options)
              : { stopReason: "stop", content: [{ type: "text", text: reply }] },
        };
      },
    },
  });

  return { h, ctx, calls, getName: () => currentName };
}

async function waitFor(predicate, label) {
  for (let i = 0; i < 40; i++) {
    if (predicate()) return;
    await new Promise((resolveWait) => setTimeout(resolveWait, 5));
  }
  throw new Error(`timed out waiting for ${label}`);
}

await runTests(
  {
    "defaultRexWindowLabel / isDefaultRexWindowLabel detect default Rex tab labels": async () => {
      const id = "window:01a2a29f-c311-7db1-9b88-3abd4edf5c73";
      assert(defaultRexWindowLabel(id) === "Window 4edf5c73", "label from window id suffix");
      assert(isDefaultRexWindowLabel(id, "Window 4edf5c73") === true, "default label should match");
      assert(isDefaultRexWindowLabel(id, undefined) === true, "missing label treated as default");
      assert(isDefaultRexWindowLabel(id, "Custom tab") === false, "custom label should not match");
      assert(defaultRexWindowLabel("window:short") === undefined, "short id has no default label");
    },

    "sanitizeSessionName normalizes model output": async () => {
      assert(sanitizeSessionName('"Fix Auth Callback!"') === "fix-auth-callback", "quoted title not normalized");
      assert(sanitizeSessionName("Session name: Fix Auth") === "fix-auth", "label not stripped");
      assert(sanitizeSessionName("```\ndebug-session-renaming\n```") === "debug-session-renaming", "code fence not handled");
      assert(sanitizeSessionName("   \n") === undefined, "blank output should be rejected");
      assert(sanitizeSessionName("---") === undefined, "punctuation-only output should be rejected");
      const long = sanitizeSessionName("a".repeat(MAX_SESSION_NAME_LENGTH + 12));
      assert(long.length === MAX_SESSION_NAME_LENGTH, "long name not capped");
    },

    "collectRenameContext keeps first user message and recent user/assistant exchange": async () => {
      const context = collectRenameContext([
        { role: "user", content: "Original topic" },
        msg("assistant", "First answer"),
        msg("toolResult", "ignored"),
        msg("assistant", "Maybe a tool call text? no, assistant text"),
        msg("user", "New topic: debug the nix build"),
        msg("assistant", "Looking at the nix build"),
      ]);

      assert(context?.firstUser === "Original topic", "first user message missing");
      assert(context.recent.length === 5, "recent list should contain user/assistant messages only");
      assert(context.recent.at(-1).role === "assistant", "recent order wrong");
      assert(context.recent.at(-1).text.includes("nix build"), "latest assistant text missing");

      const prompt = buildRenamePrompt(context);
      assert(prompt.includes("Original topic"), "prompt omitted first message");
      assert(prompt.includes("User: New topic"), "prompt omitted recent user message");
      assert(prompt.includes("Assistant: Looking at the nix build"), "prompt omitted recent assistant message");

      assert(collectRenameContext([msg("assistant", "No user yet")]) === undefined, "assistant-only session should not rename");
    },

    "/rename asks the active session model and applies the generated name": async () => {
      const { h, ctx, calls, getName } = setup({
        messages: [msg("user", "help me fix auth"), msg("assistant", "sure"), msg("user", "actually debug the nix build")],
        reply: "Debug Nix Build",
      });

      await h.runCommand("rename", "", ctx);

      assert(calls.length === 1, "model was not called once");
      assert(calls[0].model === MODEL, "did not use the active session model");
      assert(calls[0].options.maxRetries === 0, "rename should not retry");
      assert(calls[0].options.cacheRetention === "none", "rename should not touch cache");
      assert(calls[0].options.maxTokens >= 1024, "token budget must cover reasoning models");
      assert(calls[0].options.sessionId === "test-session", "rename must pass the session id for provider routing");
      assert(calls[0].context.messages[0].content[0].text.includes("actually debug the nix build"), "prompt missed the shift");
      assert(getName() === "debug-nix-build", "generated name not applied");
      assert(ctx.ui.notifications.some((n) => n.type === "info" && n.message.includes("debug-nix-build")), "rename notification missing");
    },

    "/rename routes a virtual (blended) model through streamSimple": async () => {
      const virtual = { provider: "blended", id: "flash-pool", api: "pi-virtual" };
      const { h, ctx, calls, getName } = setup({
        messages: [msg("user", "help me fix auth")],
        model: virtual,
        reply: "fix-auth-callback",
      });

      await h.runCommand("rename", "", ctx);

      assert(calls.length === 1, "virtual model was not routed once");
      assert(calls[0].model === virtual, "did not ask the registry to route the active model");
      assert(getName() === "fix-auth-callback", "routed rename did not apply the name");
      assert(
        !ctx.ui.notifications.some((n) => n.type === "error"),
        `rename failed on a virtual model: ${ctx.ui.notifications.map((n) => n.message).join("; ")}`,
      );
    },

    "/rename <name> sets an exact name without calling the model": async () => {
      const { h, ctx, calls, getName } = setup({ messages: [msg("user", "anything")] });

      await h.runCommand("rename", "Exact Name", ctx);

      assert(calls.length === 0, "literal rename called the model");
      assert(getName() === "Exact Name", "literal name not applied");
      assert(ctx.ui.notifications[0].message.includes("Exact Name"), "literal rename notification missing");
    },

    "/rename reports model failure and leaves the old name alone": async () => {
      const { h, ctx, getName } = setup({
        messages: [msg("user", "help")],
        name: "existing-name",
        respond: async () => {
          throw new Error("provider offline");
        },
      });

      await h.runCommand("rename", "", ctx);

      assert(getName() === "existing-name", "failed rename overwrote the name");
      assert(ctx.ui.notifications.some((n) => n.type === "error" && n.message.includes("provider offline")), "error not reported");
    },

    "rename_session tool lets the agent rename on topic shifts": async () => {
      const { h, ctx, getName } = setup({
        messages: [msg("user", "we are done with the extension"), msg("user", "now fix the session sync")],
        reply: "fix-session-sync",
      });

      const tool = h.tools.get("rename_session");
      assert(tool, "rename_session tool not registered");
      const result = await tool.execute("tool-1", {}, undefined, undefined, ctx);

      assert(getName() === "fix-session-sync", "tool did not rename the session");
      assert(result.content[0].text.includes("fix-session-sync"), "tool result text missing name");
      assert(result.details.name === "fix-session-sync", "tool details missing name");
      assert(tool.promptGuidelines?.some((line) => line.includes("rename_session")), "tool guideline must name the tool");
    },

    "rename_session tool returns an error result when naming fails": async () => {
      const { h, ctx, getName } = setup({
        messages: [msg("user", "help")],
        name: "old-name",
        respond: async () => ({ stopReason: "error", errorMessage: "no quota", content: [] }),
      });

      const tool = h.tools.get("rename_session");
      const result = await tool.execute("tool-1", {}, undefined, undefined, ctx);

      assert(result.isError === true, "failure result not flagged");
      assert(result.content[0].text.includes("no quota"), "failure text missing reason");
      assert(getName() === "old-name", "failed tool overwrote the name");
    },

    "agent_settled auto-names an unnamed session once": async () => {
      const { h, ctx, calls, getName } = setup({
        messages: [msg("user", "make a session namer"), msg("assistant", "Done")],
        reply: "build-session-namer",
      });

      await h.drive("session_start", { reason: "startup" }, ctx);
      await h.drive("agent_settled", { aborted: false }, ctx);

      await waitFor(() => getName() === "build-session-namer", "auto name");
      assert(calls.length === 1, "auto name should call model once");
      assert(ctx.ui.notifications.some((n) => n.message.includes("build-session-namer")), "auto name notification missing");

      await h.drive("agent_settled", { aborted: false }, ctx);
      await new Promise((resolveWait) => setTimeout(resolveWait, 10));
      assert(calls.length === 1, "auto naming retried on a later turn");
    },

    "auto naming skips named sessions and does not retry after failure": async () => {
      const named = setup({
        messages: [msg("user", "already named"), msg("assistant", "ok")],
        name: "manual-name",
      });
      await named.h.drive("session_start", { reason: "resume" }, named.ctx);
      await named.h.drive("agent_settled", { aborted: false }, named.ctx);
      await new Promise((resolveWait) => setTimeout(resolveWait, 10));
      assert(named.calls.length === 0, "named session was auto-renamed");
      assert(named.getName() === "manual-name", "existing name was overwritten");

      const failing = setup({
        messages: [msg("user", "fail once"), msg("assistant", "ok")],
        respond: async () => {
          throw new Error("offline");
        },
      });
      await failing.h.drive("session_start", { reason: "startup" }, failing.ctx);
      await failing.h.drive("agent_settled", { aborted: false }, failing.ctx);
      await waitFor(() => failing.calls.length === 1, "auto failure attempt");
      await failing.h.drive("agent_settled", { aborted: false }, failing.ctx);
      await new Promise((resolveWait) => setTimeout(resolveWait, 10));
      assert(failing.calls.length === 1, "auto naming retried after failure");
      assert(failing.getName() === undefined, "failed auto naming set a name");
    },
  },
  { name: "session-rename tests" },
).finally(() => {
  if (originalRexBlock === undefined) delete process.env.REX_BLOCK;
  else process.env.REX_BLOCK = originalRexBlock;
});
