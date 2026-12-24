// Behavioral tests for dl.ts.
import { registerHooks } from "node:module";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { resolve } from "./pi-resolve-hook.mjs";
import { assert, runTests, tempDir } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const {
  DEFAULT_MODEL_ID,
  FALLBACK_MODELS,
  createDlExtension,
  dlKeyPath,
  fetchDlModels,
  modelLabel,
  parseModels,
  planName,
  providerName,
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
  const setModelCalls = [];
  const settings = options.settings ?? { retry: { enabled: true } };
  return {
    calls,
    handlers,
    setModelCalls,
    pi: {
      registerProvider(name, config) {
        calls.push({ name, config });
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
