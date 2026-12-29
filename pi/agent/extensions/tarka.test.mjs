// Metadata and retry-option checks for the Tarka provider extension.
// Run from the repo root: node pi/agent/extensions/tarka.test.mjs
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import { registerHooks } from "node:module";
import { dirname, join } from "node:path";
import { resolve } from "./pi-resolve-hook.mjs";

registerHooks({ resolve });

const tarka = await import(new URL("./providers/tarka.ts", import.meta.url));

let registered;
tarka.default({
  registerProvider(id, config) {
    registered = { id, config };
  },
});

assert.equal(registered.id, tarka.TARKA_PROVIDER);
assert.equal(registered.config.baseUrl, "https://tarka.rest/v1");
assert.equal(registered.config.api, "openai-completions");
assert.equal(registered.config.apiKey, undefined, "key comes from Pi auth.json");
assert.equal(typeof registered.config.streamSimple, "function");
assert.ok(registered.config.models.length >= 7);

for (const model of registered.config.models) {
  assert.equal(model.type, "chat", `${model.id} is a chat model`);
  assert.ok(model.contextWindow > 0 && model.maxTokens > 0, `${model.id} limits`);
  assert.deepEqual(model.input, ["text"]);
  assert.equal(model.cost.cacheWrite, 0);
  assert.equal(model.compat.maxTokensField, "max_tokens");
  assert.equal(model.compat.supportsDeveloperRole, false);
}

const deepseek = registered.config.models.find((model) => model.id === "deepseek-v4.1-flash");
assert.ok(deepseek.reasoning);
assert.equal(deepseek.thinkingLevelMap.off, "none");
assert.equal(deepseek.thinkingLevelMap.medium, "high");
assert.equal(deepseek.thinkingLevelMap.max, "max");
assert.equal(deepseek.maxTokens, 393216);

const free = registered.config.models.find((model) => model.id === "inkling-2-mini");
assert.ok(free);
assert.equal(free.cost.input, 0);
assert.equal(free.reasoning, false);

// Tarka provider requests always carry bounded provider-level retries,
// even when Pi's global setting passes maxRetries: 0.
const defaults = tarka.tarkaStreamOptions({});
assert.equal(defaults.maxRetries, tarka.TARKA_PROVIDER_MAX_RETRIES);
assert.equal(defaults.maxRetryDelayMs, tarka.TARKA_PROVIDER_MAX_RETRY_DELAY_MS);
assert.equal(tarka.tarkaStreamOptions({ maxRetries: 0 }).maxRetries, tarka.TARKA_PROVIDER_MAX_RETRIES);
assert.equal(tarka.tarkaStreamOptions({ maxRetries: 12 }).maxRetries, 12);
assert.equal(tarka.tarkaStreamOptions({ maxRetryDelayMs: 5000 }).maxRetryDelayMs, 5000);

console.log("tarka extension: ok");

// Tarka streams `reasoning` but rejects it on replay; normalize to reasoning_content.
const payload = tarka.normalizeTarkaPayload({
  messages: [
    { role: "user", content: "hi" },
    { role: "assistant", content: "ok", reasoning: "because" },
    { role: "assistant", content: "ok", reasoning_content: "kept" },
  ],
});
assert.equal(payload.messages[1].reasoning, undefined);
assert.equal(payload.messages[1].reasoning_content, "because");
assert.equal(payload.messages[2].reasoning_content, "kept");
console.log("tarka payload normalization: ok");

// Seat key resolution: auth.json entry shapes and env override.
assert.equal(tarka.seatKeyFromAuth({ "tarka-seat": { type: "api_key", key: "sk1" } }), "sk1");
assert.equal(tarka.seatKeyFromAuth({ "tarka-seat": "rawkey" }), "rawkey");
assert.equal(tarka.seatKeyFromAuth({ "tarka-seat": { type: "api_key" } }), undefined);
assert.equal(tarka.seatKeyFromAuth({}), undefined);
assert.equal(tarka.seatKeyFromAuth(), undefined);
assert.equal(tarka.resolveTarkaSeatKey({ PI_CODING_AGENT_DIR: "/nonexistent/nope" }), undefined);
const tmpAuth = await fs.promises.mkdtemp(join(os.tmpdir(), "tarka-seat-"));
await fs.promises.writeFile(
  join(tmpAuth, "auth.json"),
  JSON.stringify({ "tarka-seat": { type: "api_key", key: "tk_live_plan_00" } }),
);
assert.equal(tarka.resolveTarkaSeatKey({ PI_CODING_AGENT_DIR: tmpAuth }), "tk_live_plan_00");
assert.equal(
  tarka.resolveTarkaSeatKey({ TARKA_PLAN_KEY: "tk_live_plan_env", PI_CODING_AGENT_DIR: tmpAuth }),
  "tk_live_plan_env",
);
await fs.promises.rm(tmpAuth, { recursive: true, force: true });
console.log("tarka seat key resolution: ok");

// Seat 403 (key_access_unavailable) retry: bounded, response never converted.
const ok200 = () => new Response('{"choices":[{"message":{"content":"OK"}}],"usage":{}}', { status: 200 });
const seat403 = () => new Response('{"error":{"code":"key_access_unavailable","message":"key_access_unavailable"}}', { status: 403 });
const seatOther403 = () => new Response('{"error":{"code":"invalid_api_key"}}', { status: 403 });

{
  const seen = [];
  const fetchOk = tarka.makeSeatRetryFetch(() => { seen.push(1); return Promise.resolve(seat403()); }, [1, 1]);
  const res = await fetchOk("https://t", {});
  assert.equal(res.status, 403);
  assert.equal((await res.text()).includes("key_access_unavailable"), true);
  assert.equal(seen.length, 3); // original + 2 bounded retries
}
{
  let calls = 0;
  const fetchRecovers = tarka.makeSeatRetryFetch(() => { calls++; return Promise.resolve(calls < 2 ? seat403() : ok200()); }, [1, 1]);
  const res = await fetchRecovers("https://t", {});
  assert.equal(res.status, 200);
  assert.equal(calls, 2);
}
{
  let calls = 0;
  const fetchOther = tarka.makeSeatRetryFetch(() => { calls++; return Promise.resolve(seatOther403()); }, [1, 1]);
  const res = await fetchOther("https://t", {});
  assert.equal(res.status, 403);
  assert.equal((await res.text()).includes("invalid_api_key"), true);
  assert.equal(calls, 1); // non-seat 403 passes through untouched
}
console.log("tarka seat 403 retry: ok");
