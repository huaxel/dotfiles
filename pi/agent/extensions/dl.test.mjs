// Behavioral tests for dl.ts.
import { registerHooks } from "node:module";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { resolve } from "./pi-resolve-hook.mjs";
import { assert, runTests, tempDir } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const {
  DEFAULT_BASE_URL,
  DEFAULT_MODEL_ID,
  FALLBACK_MODELS,
  compactTokens,
  createDlExtension,
  dlBudgetExhausted,
  envDlKey,
  escapeLiteralApiKey,
  dlKeyPath,
  fetchDlModels,
  fetchDlUsage,
  formatUsage,
  modelLabel,
  parseModels,
  planName,
  providerName,
  readDlCredential,
  readDlKey,
} = await import(new URL("./dl.ts", import.meta.url));

function writeKey(dir, value = { version: 1, key: "dl_sk_test", baseUrl: "https://api.dl.new", plan: "plus" }) {
  const file = join(dir, "directionallylocal", "dl-key.json");
  mkdirSync(join(dir, "directionallylocal"), { recursive: true });
  writeFileSync(file, JSON.stringify(value));
  return file;
}

function mockPi(options = {}) {
  const calls = [];
  const handlers = new Map();
  const commands = new Map();
  const setModelCalls = [];
  const settings = options.settings ?? { retry: { enabled: true } };
  return {
    calls,
    handlers,
    commands,
    setModelCalls,
    pi: {
      registerProvider(name, config) {
        calls.push({ name, config });
      },
      registerCommand(name, options) {
        commands.set(name, options);
      },
      on(event, handler) {
        const list = handlers.get(event) ?? [];
        list.push(handler);
        handlers.set(event, list);
      },
      getSettings() {
        return settings;
      },
      async setModel(model) {
        setModelCalls.push(model);
        return options.setModelResult ?? true;
      },
    },
  };
}

async function emitProviderResponse(handlers, status, ctx) {
  for (const handler of handlers.get("after_provider_response") ?? []) {
    await handler({ status, headers: {} }, ctx);
  }
}

async function emitBeforeSettle(handlers, outcome, ctx) {
  let result;
  for (const handler of handlers.get("agent_before_settle") ?? []) {
    const next = await handler(
      { type: "agent_before_settle", outcome, entries: [], continue: false, context: {} },
      ctx,
    );
    if (next !== undefined) result = next;
  }
  return result;
}

function switchCtx({ provider = "anthropic", model, notifications = [] } = {}) {
  const found = [];
  const ctx = {
    model: { provider, id: "claude-opus-5-5" },
    modelRegistry: {
      find(providerId, modelId) {
        found.push([providerId, modelId]);
        return model;
      },
    },
    ui: {
      notify(message, type) {
        notifications.push({ message, type });
      },
    },
  };
  return { ctx, found, notifications };
}

function commandCtx() {
  const notifications = [];
  return {
    ctx: {
      ui: {
        notify(message, type) {
          notifications.push({ message, type });
        },
      },
    },
    notifications,
  };
}

async function runCommand(commands, name, args = "") {
  const command = commands.get(name);
  assert(command !== undefined, `${name} is registered`);
  const { ctx, notifications } = commandCtx();
  await command.handler(args, ctx);
  return notifications;
}

function fakeFetch(handler) {
  const requests = [];
  const fetch = async (url, init) => {
    requests.push({ url, init });
    return handler(url, init);
  };
  return { fetch, requests };
}

function modelsResponse(data) {
  return {
    ok: true,
    json: async () => ({ object: "list", data }),
  };
}

await runTests(
  {
    "plans and model labels follow dl naming": async () => {
      assert(planName(null) === "Free", "no plan is Free");
      assert(planName("plus") === "Plus", "plus capitalizes");
      assert(planName("fast20") === "Fast $20", "fast plan keeps its dollar name");
      assert(providerName(null) === "dl", "free provider is dl");
      assert(providerName("plus") === "dl (Plus)", "paid provider shows the plan");
      assert(
        modelLabel({ id: "moonshotai/kimi-k3.1-pro" }, "plus") === "dl / Kimi K3.1 (Plus)",
        "known model uses dl's label",
      );
      assert(
        modelLabel({ id: "custom/model", name: "Custom Model" }, "starter") === "dl / Custom Model (Starter)",
        "unknown model falls back to its service name",
      );
    },

    "reads the saved key and normalizes the origin": async () => {
      const { dir, cleanup } = tempDir("dl-key-");
      try {
        const plain = writeKey(dir);
        assert((await readDlKey(plain))?.key === "dl_sk_test", "key is read");
        assert((await readDlKey(plain))?.plan === "plus", "plan is read");
        const withPath = writeKey(dir, {
          version: 1,
          key: "dl_sk_test",
          baseUrl: "https://api.dl.new/v1/",
          plan: null,
        });
        assert((await readDlKey(withPath))?.baseUrl === "https://api.dl.new", "/v1 is stripped");
        assert((await readDlKey(join(dir, "missing.json"))) === undefined, "missing file is undefined");
        writeFileSync(join(dir, "bad.json"), "not json");
        assert((await readDlKey(join(dir, "bad.json"))) === undefined, "invalid json is undefined");
        assert(
          dlKeyPath({ XDG_CONFIG_HOME: "/tmp/xdg" }, "/home/u") === "/tmp/xdg/directionallylocal/dl-key.json",
          "XDG_CONFIG_HOME is honored",
        );
      } finally {
        cleanup();
      }
    },

    "escapes literal API keys so Pi does not interpolate or execute them": async () => {
      const { dir, cleanup } = tempDir("dl-key-escape-");
      try {
        const trickyKey = "!printf pwned$HOME";
        const keyPath = writeKey(dir, {
          version: 1,
          key: trickyKey,
          baseUrl: "https://api.dl.new",
          plan: "plus",
        });
        const { fetch, requests } = fakeFetch(() =>
          modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        assert(calls[0].config.apiKey === "$!printf pwned$$HOME", "literal key escaped for Pi");
        assert(
          requests[0].init.headers.authorization === `Bearer ${trickyKey}`,
          "raw key is still sent to dl",
        );
        assert(escapeLiteralApiKey("dl_sk_test") === "dl_sk_test", "ordinary key is unchanged");
      } finally {
        cleanup();
      }
    },

    "registers dl models from the live catalog": async () => {
      const { dir, cleanup } = tempDir("dl-ext-");
      try {
        const keyPath = writeKey(dir);
        const { fetch, requests } = fakeFetch(() =>
          modelsResponse([
            {
              id: "deepseek/deepseek-v4.1-flash-1214",
              name: "DeepSeek V4.1 Flash 1214",
              context_window: 1048576,
              max_output_tokens: 65536,
              vision: true,
            },
            {
              id: "z-ai/glm-5.3-flash",
              name: "GLM 5.3 Flash",
              context_window: 1048576,
              max_output_tokens: 32768,
              vision: false,
            },
          ]),
        );
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        assert(requests.length === 1, "catalog fetched once");
        assert(requests[0].url === "https://api.dl.new/v1/models", "catalog URL");
        assert(requests[0].init.headers.authorization === "Bearer dl_sk_test", "bearer key");
        assert(requests[0].init.headers["x-dl-harness"] === "pi", "harness header");

        assert(calls.length === 1, "provider registered");
        assert(calls[0].name === "dl", "provider id");
        const config = calls[0].config;
        assert(config.name === "dl (Plus)", "provider heading");
        assert(config.baseUrl === "https://api.dl.new/v1", "base URL");
        assert(config.apiKey === "dl_sk_test", "api key");
        assert(config.api === "openai-completions", "api type");
        assert(config.headers["x-dl-harness"] === "pi", "provider harness header");
        assert(config.models.length === 2, "both models registered");
        const [deepseek, glm] = config.models;
        assert(deepseek.id === "deepseek/deepseek-v4.1-flash-1214", "model id");
        assert(deepseek.name === "dl / DeepSeek V4.1 Flash 1214 (Plus)", "model label");
        assert(deepseek.reasoning === true, "reasoning on");
        assert(deepseek.input.includes("image"), "vision input");
        assert(deepseek.contextWindow === 1048576, "context window");
        assert(deepseek.maxTokens === 65536, "output limit");
        assert(deepseek.compat.maxTokensField === "max_tokens", "compat flags on the model");
        assert(deepseek.compat.sendSessionAffinityHeaders === true, "session affinity on");
        assert(glm.input.length === 1 && glm.input[0] === "text", "text-only model");
        assert(
          config.models.every((model) => model.compat.promptCacheKeyMode === "disabled"),
          "compat applied to every model",
        );
      } finally {
        cleanup();
      }
    },

    "falls back to DeepSeek when the catalog cannot be read": async () => {
      const { dir, cleanup } = tempDir("dl-fallback-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => {
          throw new Error("offline");
        });
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        assert(calls.length === 1, "provider still registered");
        assert(calls[0].config.models.length === 1, "one fallback model");
        assert(calls[0].config.models[0].id === DEFAULT_MODEL_ID, "fallback is DeepSeek");
        assert(calls[0].config.models[0].name === "dl / DeepSeek V4.1 Flash 1214 (Plus)", "fallback label");
      } finally {
        cleanup();
      }
    },

    "registers nothing when dl has no saved key": async () => {
      const { dir, cleanup } = tempDir("dl-nokey-");
      try {
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath: join(dir, "missing.json") })(pi);
        assert(calls.length === 0, "no provider without a key");
      } finally {
        cleanup();
      }
    },

    "uses DL_API_KEY / DL_BASE_URL when there is no sign-in file": async () => {
      const { dir, cleanup } = tempDir("dl-env-");
      try {
        assert(envDlKey({}) === undefined, "no env key means no credential");
        assert(envDlKey({ DL_API_KEY: "k" }).baseUrl === DEFAULT_BASE_URL, "default base URL");
        assert(
          (await readDlCredential(join(dir, "missing.json"), { DL_BASE_URL: "nope" })) === undefined,
          "a base URL alone is not a credential",
        );

        const { fetch, requests } = fakeFetch(() =>
          modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { calls, pi } = mockPi();
        await createDlExtension({
          keyPath: join(dir, "missing.json"),
          env: { DL_API_KEY: "dl_sk_env", DL_BASE_URL: "https://gateway.example/v1/" },
          fetch,
        })(pi);

        assert(calls.length === 1, "env credential registers the provider");
        assert(calls[0].config.apiKey === "dl_sk_env", "env key is used");
        assert(calls[0].config.name === "dl", "env credential has no plan");
        assert(calls[0].config.baseUrl === "https://gateway.example/v1", "env base URL is normalized");
        assert(requests[0].url === "https://gateway.example/v1/models", "catalog uses env base URL");
      } finally {
        cleanup();
      }
    },

    "saved dl login key wins over a stale env key": async () => {
      const { dir, cleanup } = tempDir("dl-env-precedence-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));
        const { calls, pi } = mockPi();
        await createDlExtension({
          keyPath,
          env: { DL_API_KEY: "dl_sk_stale", DL_BASE_URL: "https://gateway.example" },
          fetch,
        })(pi);

        assert(calls[0].config.apiKey === "dl_sk_test", "file key beats stale env key");
        assert(calls[0].config.name === "dl (Plus)", "plan still comes from the file");
        assert(calls[0].config.baseUrl === "https://gateway.example/v1", "DL_BASE_URL still overrides origin");
      } finally {
        cleanup();
      }
    },

    "/dl-relogin activates a login that happened after Pi started": async () => {
      const { dir, cleanup } = tempDir("dl-relogin-late-");
      try {
        const keyPath = join(dir, "directionallylocal", "dl-key.json");
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));
        const { calls, commands, handlers, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        assert(calls.length === 0, "no provider before login");
        assert(commands.has("dl-relogin"), "command exists before login");

        const missing = await runCommand(commands, "dl-relogin");
        assert(missing[0]?.type === "warning", "warns when there is still no key");
        assert(calls.length === 0, "still no provider");

        writeKey(dir);
        const ready = await runCommand(commands, "dl-relogin");
        assert(calls.length === 1, "provider registered after login");
        assert(calls[0].config.apiKey === "dl_sk_test", "new key is used");
        assert(ready[0]?.message.includes("dl provider ready"), "ready notification");
        assert(ready[0]?.type === "info", "ready is info");
        assert((handlers.get("after_provider_response") ?? []).length === 1, "one limit handler");
      } finally {
        cleanup();
      }
    },

    "/dl-relogin reloads a changed key without restarting Pi": async () => {
      const { dir, cleanup } = tempDir("dl-relogin-change-");
      try {
        const keyPath = writeKey(dir, {
          version: 1,
          key: "dl_sk_old",
          baseUrl: "https://api.dl.new",
          plan: "free",
        });
        const { fetch, requests } = fakeFetch((_url, init) =>
          modelsResponse(
            init.headers.authorization === "Bearer dl_sk_new"
              ? [{ id: "tencent/hy4-flash", name: "Hy4 Flash", vision: false }]
              : [{ id: DEFAULT_MODEL_ID, name: "Old Flash", vision: true }],
          ),
        );
        const { calls, commands, handlers, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        assert(calls[0].config.apiKey === "dl_sk_old", "old key at startup");
        assert(calls[0].config.name === "dl", "free plan at startup");

        const unchanged = await runCommand(commands, "dl-relogin");
        assert(unchanged[0]?.message.includes("already loaded"), "unchanged key is reported");
        assert(calls.length === 1, "unchanged key does not re-register");

        writeKey(dir, {
          version: 1,
          key: "dl_sk_new",
          baseUrl: "https://api.dl.new",
          plan: "plus",
        });
        const reloaded = await runCommand(commands, "dl-relogin");
        assert(calls.length === 2, "changed key re-registers the provider");
        assert(calls[1].config.apiKey === "dl_sk_new", "new key registered");
        assert(calls[1].config.name === "dl (Plus)", "new plan registered");
        assert(calls[1].config.models[0].id === "tencent/hy4-flash", "catalog refreshed for new key");
        assert(requests.length === 2, "catalog fetched at startup and after the changed login");
        assert(reloaded[0]?.message.includes("dl key reloaded"), "reload notification");
        assert((handlers.get("after_provider_response") ?? []).length === 1, "limit handler not duplicated");
        assert((handlers.get("agent_before_settle") ?? []).length === 1, "settle handler not duplicated");
      } finally {
        cleanup();
      }
    },

    "/dl-usage reports remaining subscription budget": async () => {
      const { dir, cleanup } = tempDir("dl-usage-");
      try {
        const keyPath = writeKey(dir);
        const usage = {
          plan: "plus",
          resetsAt: "2026-12-28T00:00:00.000Z",
          budget: { left: 79410390, sharePct: 86.7, usedShare: 0.867 },
        };
        const { fetch, requests } = fakeFetch((url) =>
          url.endsWith("/v1/usage")
            ? { ok: true, json: async () => usage }
            : modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { commands, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        assert(requests.every((r) => r.init.headers["x-dl-harness"] === "pi"), "harness header on all calls");
        const notes = await runCommand(commands, "dl-usage");
        assert(requests.at(-1).url === "https://api.dl.new/v1/usage", "usage endpoint called");
        assert(requests.at(-1).init.headers.authorization === "Bearer dl_sk_test", "usage uses the saved key");
        assert(notes[0]?.type === "info", "usage is an info notification");
        assert(
          notes[0]?.message.includes("Plus · 79.4M left this week (87% used)"),
          "notification shows remaining budget",
        );
        assert(notes[0]?.message.includes("resets"), "notification includes reset time");
      } finally {
        cleanup();
      }
    },

    "/dl-usage warns when usage is unavailable and when there is no key": async () => {
      const { dir, cleanup } = tempDir("dl-usage-fail-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch((url) =>
          url.endsWith("/v1/usage")
            ? { ok: false }
            : modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { commands, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        const failed = await runCommand(commands, "dl-usage");
        assert(failed[0]?.type === "warning", "bad usage response warns");
        assert(failed[0]?.message.includes("did not return"), "explains the bad response");

        const { commands: noKeyCommands, pi: noKeyPi } = mockPi();
        await createDlExtension({ keyPath: join(dir, "missing.json"), fetch })(noKeyPi);
        const noKey = await runCommand(noKeyCommands, "dl-usage");
        assert(noKey[0]?.type === "warning", "no key warns");
        assert(noKey[0]?.message.includes("dl login"), "points to dl login");
      } finally {
        cleanup();
      }
    },

    "usage helpers are defensive about malformed responses": async () => {
      assert(compactTokens(79410390) === "79.4M", "millions");
      assert(compactTokens(1_200_000_000) === "1.2B", "billions");
      assert(compactTokens(950) === "950", "small numbers");
      assert(formatUsage(undefined) === undefined, "no payload");
      assert(formatUsage({ budget: null }) === undefined, "no budget");
      assert(formatUsage({ budget: { left: 10 } }) === undefined, "no percentage");
      assert(formatUsage({ budget: { sharePct: 50 } }) === undefined, "no left");
      assert(
        formatUsage({ plan: "free", budget: { left: 0, usedShare: 0.5 } })?.startsWith("Free · 0 left"),
        "free plan label and zero left",
      );
      assert(
        (await fetchDlUsage("https://x", "k", { fetch: async () => ({ ok: false }) })) === undefined,
        "non-ok usage is undefined",
      );
    },

    "refreshModels fetches a fresh catalog": async () => {
      const { dir, cleanup } = tempDir("dl-refresh-");
      try {
        const keyPath = writeKey(dir);
        let call = 0;
        const { fetch, requests } = fakeFetch(() => {
          call += 1;
          if (call === 1) {
            return modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]);
          }
          return modelsResponse([
            { id: DEFAULT_MODEL_ID, vision: true },
            { id: "tencent/hy4-flash", name: "Hy4 Flash", context_window: 1048576, max_output_tokens: 65536 },
          ]);
        });
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        const refreshed = await calls[0].config.refreshModels({ signal: new AbortController().signal });
        assert(requests.length === 2, "refresh fetched the catalog again");
        assert(refreshed.length === 2, "refreshed list returned");
        assert(refreshed[1].name === "dl / Hy4 Flash (Plus)", "refreshed label");
        assert(requests[1].init.signal instanceof AbortSignal, "external signal propagated");
      } finally {
        cleanup();
      }
    },

    "refreshModels skips network work during Pi's offline phase or after abort": async () => {
      const { dir, cleanup } = tempDir("dl-refresh-offline-");
      try {
        const keyPath = writeKey(dir);
        const { fetch, requests } = fakeFetch(() =>
          modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { calls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        const afterStartup = requests.length;

        const offline = await calls[0].config.refreshModels({
          allowNetwork: false,
          signal: new AbortController().signal,
        });
        assert(requests.length === afterStartup, "offline refresh makes no request");
        assert(offline[0]?.id === DEFAULT_MODEL_ID, "offline refresh returns the known catalog");

        const aborted = new AbortController();
        aborted.abort();
        const cancelled = await calls[0].config.refreshModels({
          allowNetwork: true,
          signal: aborted.signal,
        });
        assert(requests.length === afterStartup, "aborted refresh makes no request");
        assert(cancelled[0]?.id === DEFAULT_MODEL_ID, "aborted refresh returns the known catalog");
      } finally {
        cleanup();
      }
    },

    "refreshModels keeps the limit fallback on a current model": async () => {
      const { dir, cleanup } = tempDir("dl-refresh-target-");
      try {
        const keyPath = writeKey(dir);
        let call = 0;
        const { fetch } = fakeFetch(() => {
          call += 1;
          return call === 1
            ? modelsResponse([{ id: DEFAULT_MODEL_ID, name: "Old Flash", vision: true }])
            : modelsResponse([{ id: "deepseek/new-flash", name: "New Flash", vision: true }]);
        });
        const { calls, handlers, setModelCalls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);
        await calls[0].config.refreshModels({ signal: new AbortController().signal });

        const newModel = { provider: "dl", id: "deepseek/new-flash" };
        const { ctx, found, notifications } = switchCtx({ model: newModel });
        await emitProviderResponse(handlers, 429, ctx);

        assert(
          found.length === 1 && found[0][1] === "deepseek/new-flash",
          "limit fallback uses the refreshed model",
        );
        assert(setModelCalls.length === 1 && setModelCalls[0] === newModel, "switch attempted");
        assert(
          notifications[0]?.message.includes("New Flash"),
          "notification names the refreshed model",
        );
      } finally {
        cleanup();
      }
    },

    "switches to dl when another provider hits a limit": async () => {
      const { dir, cleanup } = tempDir("dl-limit-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() =>
          modelsResponse([{ id: DEFAULT_MODEL_ID, name: "DeepSeek V4.1 Flash 1214", vision: true }]),
        );
        const { handlers, setModelCalls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        const dlModel = { provider: "dl", id: DEFAULT_MODEL_ID };
        const { ctx, found, notifications } = switchCtx({ model: dlModel });
        await emitProviderResponse(handlers, 429, ctx);

        assert(found.length === 1 && found[0][0] === "dl" && found[0][1] === DEFAULT_MODEL_ID, "looks up the dl model");
        assert(setModelCalls.length === 1 && setModelCalls[0] === dlModel, "switches to the dl model");
        assert(notifications.length === 1, "notifies once");
        assert(
          notifications[0].message === "Pi hit the provider's limit and continued on dl (DeepSeek V4.1 Flash 1214).",
          "notification names dl and the model",
        );
        assert(notifications[0].type === "info", "notification is info");

        // 402 is also a limit, and a second limit on another provider switches again.
        await emitProviderResponse(handlers, 402, ctx);
        assert(setModelCalls.length === 2, "402 also switches");
      } finally {
        cleanup();
      }
    },

    "does not switch to dl when dl's own budget is exhausted": async () => {
      const { dir, cleanup } = tempDir("dl-exhausted-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch((url) =>
          url.endsWith("/v1/usage")
            ? { ok: true, json: async () => ({ budget: { left: 0, sharePct: 100, usedShare: 1 } }) }
            : modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]),
        );
        const { handlers, setModelCalls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        const { ctx, notifications } = switchCtx({ model: { provider: "dl", id: DEFAULT_MODEL_ID } });
        await emitProviderResponse(handlers, 429, ctx);
        assert(setModelCalls.length === 0, "stays on the original provider");
        assert(notifications.length === 1 && notifications[0].type === "warning", "warns once");
        assert(notifications[0].message.includes("budget is exhausted"), "explains why it did not switch");
      } finally {
        cleanup();
      }
    },

    "budget helper distinguishes exhausted from remaining budget": async () => {
      assert(dlBudgetExhausted({ budget: { left: 0, sharePct: 100 } }) === true, "zero left");
      assert(dlBudgetExhausted({ budget: { usedShare: 1 } }) === true, "100% used");
      assert(dlBudgetExhausted({ budget: { left: 10, sharePct: 50 } }) === false, "budget remains");
      assert(dlBudgetExhausted({}) === false, "unknown payload is not exhausted");
      assert(dlBudgetExhausted(undefined) === false, "missing payload is not exhausted");
    },

    "does not switch for other statuses or when already on dl": async () => {
      const { dir, cleanup } = tempDir("dl-nolimit-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));
        const { handlers, setModelCalls, pi } = mockPi();
        await createDlExtension({ keyPath, fetch })(pi);

        const dlModel = { provider: "dl", id: DEFAULT_MODEL_ID };
        const other = switchCtx({ model: dlModel });
        await emitProviderResponse(handlers, 500, other.ctx);
        assert(setModelCalls.length === 0, "500 does not switch");

        const onDl = switchCtx({ provider: "dl", model: dlModel });
        await emitProviderResponse(handlers, 429, onDl.ctx);
        assert(setModelCalls.length === 0, "already on dl does not switch");
        assert(onDl.notifications.length === 0, "no notification when already on dl");
      } finally {
        cleanup();
      }
    },

    "stays quiet when the dl model is missing or the switch fails": async () => {
      const { dir, cleanup } = tempDir("dl-switchfail-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));

        const missing = mockPi();
        await createDlExtension({ keyPath, fetch })(missing.pi);
        const noModel = switchCtx({ model: undefined });
        await emitProviderResponse(missing.handlers, 429, noModel.ctx);
        assert(missing.setModelCalls.length === 0, "no switch without a dl model");
        assert(noModel.notifications.length === 0, "no notification without a dl model");

        const refused = mockPi({ setModelResult: false });
        await createDlExtension({ keyPath, fetch })(refused.pi);
        const failed = switchCtx({ model: { provider: "dl", id: DEFAULT_MODEL_ID } });
        await emitProviderResponse(refused.handlers, 429, failed.ctx);
        assert(refused.setModelCalls.length === 1, "setModel was attempted");
        assert(failed.notifications.length === 0, "no notification when setModel refuses");
      } finally {
        cleanup();
      }
    },

    "registers no switch handler without a saved key": async () => {
      const { dir, cleanup } = tempDir("dl-nohandler-");
      try {
        const { handlers, pi } = mockPi();
        await createDlExtension({ keyPath: join(dir, "missing.json") })(pi);
        assert((handlers.get("after_provider_response") ?? []).length === 0, "no limit handler without a key");
        assert((handlers.get("agent_before_settle") ?? []).length === 0, "no settle handler without a key");
      } finally {
        cleanup();
      }
    },

    "continues the failed turn once on dl when retry is disabled": async () => {
      const { dir, cleanup } = tempDir("dl-continue-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));
        const { handlers, pi } = mockPi({ settings: { retry: { enabled: false } } });
        await createDlExtension({ keyPath, fetch })(pi);

        const dlModel = { provider: "dl", id: DEFAULT_MODEL_ID };
        const { ctx } = switchCtx({ model: dlModel });
        await emitProviderResponse(handlers, 429, ctx);
        ctx.model = { provider: "dl", id: DEFAULT_MODEL_ID };

        const continued = await emitBeforeSettle(handlers, "error", ctx);
        assert(continued !== undefined, "continue proposal returned");
        assert(continued.continue === true, "requests one continuation");
        assert(continued.entries.length === 1, "adds one hidden message");
        const entry = continued.entries[0];
        assert(entry.type === "custom_message", "draft is a custom message");
        assert(entry.customType === "dl-limit-continue", "draft has its own type");
        assert(entry.display === false, "draft is hidden from the transcript");
        assert(entry.content.includes("usage or rate limit"), "draft explains why it continues");

        const again = await emitBeforeSettle(handlers, "error", ctx);
        assert(again === undefined, "only one continuation per limit");
      } finally {
        cleanup();
      }
    },

    "leaves retry-enabled and non-error runs to Pi": async () => {
      const { dir, cleanup } = tempDir("dl-continue-off-");
      try {
        const keyPath = writeKey(dir);
        const { fetch } = fakeFetch(() => modelsResponse([{ id: DEFAULT_MODEL_ID, vision: true }]));
        const dlModel = { provider: "dl", id: DEFAULT_MODEL_ID };

        const retryOn = mockPi({ settings: { retry: { enabled: true } } });
        await createDlExtension({ keyPath, fetch })(retryOn.pi);
        const onCtx = switchCtx({ model: dlModel }).ctx;
        await emitProviderResponse(retryOn.handlers, 429, onCtx);
        onCtx.model = { provider: "dl", id: DEFAULT_MODEL_ID };
        assert((await emitBeforeSettle(retryOn.handlers, "error", onCtx)) === undefined, "no extra continue when Pi retries");

        const completed = mockPi({ settings: { retry: { enabled: false } } });
        await createDlExtension({ keyPath, fetch })(completed.pi);
        const doneCtx = switchCtx({ model: dlModel }).ctx;
        await emitProviderResponse(completed.handlers, 429, doneCtx);
        doneCtx.model = { provider: "dl", id: DEFAULT_MODEL_ID };
        assert((await emitBeforeSettle(completed.handlers, "completed", doneCtx)) === undefined, "no continue on success");
        assert((await emitBeforeSettle(completed.handlers, "error", doneCtx)) === undefined, "pending cleared after success");

        const aborted = mockPi({ settings: { retry: { enabled: false } } });
        await createDlExtension({ keyPath, fetch })(aborted.pi);
        const abortCtx = switchCtx({ model: dlModel }).ctx;
        await emitProviderResponse(aborted.handlers, 402, abortCtx);
        abortCtx.model = { provider: "dl", id: DEFAULT_MODEL_ID };
        assert((await emitBeforeSettle(aborted.handlers, "aborted", abortCtx)) === undefined, "no continue after abort");

        const elsewhere = mockPi({ settings: { retry: { enabled: false } } });
        await createDlExtension({ keyPath, fetch })(elsewhere.pi);
        const elsewhereCtx = switchCtx({ model: dlModel }).ctx;
        await emitProviderResponse(elsewhere.handlers, 429, elsewhereCtx);
        elsewhereCtx.model = { provider: "anthropic", id: "other" };
        assert((await emitBeforeSettle(elsewhere.handlers, "error", elsewhereCtx)) === undefined, "no continue after switching away");
      } finally {
        cleanup();
      }
    },

    "parses malformed catalog entries defensively": async () => {
      assert(parseModels(undefined).length === 0, "no payload");
      assert(parseModels({ data: "nope" }).length === 0, "bad data");
      const models = parseModels({
        data: [null, { name: "no id" }, { id: "  ", name: "blank" }, { id: "ok/model", context_window: -1 }],
      });
      assert(models.length === 1 && models[0].id === "ok/model", "only valid ids kept");
      assert(models[0].contextWindow === 128000, "invalid window falls back");
      assert(models[0].maxTokens === 16384, "invalid max tokens falls back");
      assert(models[0].vision === false, "vision defaults off");
      assert((await fetchDlModels("https://x", "k", { fetch: async () => ({ ok: false }) })).length === 0, "non-ok is empty");
      assert(FALLBACK_MODELS.length === 1, "fallback catalog holds DeepSeek");
    },
  },
  { name: "dl" },
);
