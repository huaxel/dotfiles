// Behavior checks for the RouterPlus usage bar extension.
// Run from the repo root: node pi/agent/extensions/routerplus-usage.test.mjs
import assert from "node:assert/strict";
import { writeFileSync } from "node:fs";
import { registerHooks } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { resolve } from "./pi-resolve-hook.mjs";
import { makeCtx, makePiHarness, tempDir } from "./pi-test-harness.mjs";

registerHooks({ resolve });

const usage = await import(new URL("./providers/routerplus-usage.ts", import.meta.url));
const agentDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const now = Date.parse("2026-12-28T10:00:00Z");
const isolatedEnv = {
  HOME: "/nonexistent",
  ROUTERPLUS_MANAGEMENT_KEY_FILE: "/nonexistent",
  ROUTERPLUS_PASS_CONFIG_FILE: "/nonexistent",
};

// --- pass parsing ----------------------------------------------------------
const passPayload = {
  balance_usd: 0,
  credited_usd: 0,
  spent_usd: 0,
  recent_attempts: [
    {
      billing_source: "house",
      cost_usd: 0,
      inference_cost_usd: 0.05,
      at: "2026-12-28T09:00:00Z",
    },
    {
      billing_source: "house",
      cost_usd: 0,
      inference_cost_usd: 0.01,
      at: "2026-11-30T09:00:00Z",
    },
    {
      billing_source: "house",
      cost_usd: 0.02,
      inference_cost_usd: 0.02,
      at: "2026-12-28T09:30:00Z",
    },
  ],
};
const pass = usage.parseRouterPlusUsage(passPayload, now, {
  env: {},
  observed: { maxRpm: 112, maxTpm: 11_103_699 },
  headers: { remainingRpm: 112, remainingTpm: 11_103_699, observedAt: now },
});
assert.equal(pass.provider, "routerplus");
assert.equal(pass.plan, "Pass Plus · $0.05 of $260 (recent 3)");
assert.equal(pass.windows[0].label, "Pass $0.05");
assert.ok(Math.abs(pass.windows[0].usedPercent - (0.05 / 260) * 100) < 1e-9);
assert.equal(pass.windows[1].label, "RPM");
assert.ok(Math.abs(pass.windows[1].usedPercent - (100 - (112 / 120) * 100)) < 1e-9);
assert.equal(pass.windows[2].label, "TPM");
assert.ok(Math.abs(pass.windows[2].usedPercent - (100 - (11_103_699 / 12_000_000) * 100)) < 1e-9);

// --- console pass page -----------------------------------------------------
const passHtml = `<!doctype html><html data-auth="in"><h2>RouterPlus Pass Plus</h2>
    <div class="ps-used">$14.06 <small>of $312 used</small></div>
    <div class="ps-bar" role="img" aria-label="5% used"><i style="clip-path:inset(0 95.5% 0 0)"></i></div>
    <div class="ps-facts"><span>Renews January 26 for $10</span><span>Card ending 5881</span></div></html>`;
const passPage = usage.parseRouterPlusPassPage(passHtml);
assert.deepEqual(passPage, {
  planName: "Pass Plus",
  usedUsd: 14.06,
  allowanceUsd: 312,
  renews: "January 26 for $10",
});
assert.equal(usage.parseRouterPlusPassPage('<html data-auth="out"></html>'), undefined);

const exactPass = usage.parseRouterPlusUsage(passPayload, now, {
  env: {},
  observed: { maxRpm: 112, maxTpm: 11_103_699 },
  headers: { remainingRpm: 112, remainingTpm: 11_103_699, observedAt: now },
  passPage,
});
assert.equal(exactPass.plan, "Pass Plus · $14.06 of $312 · renews January 26 for $10");
assert.equal(exactPass.windows[0].label, "Pass $14.06");
assert.ok(Math.abs(exactPass.windows[0].usedPercent - (14.06 / 312) * 100) < 1e-9);
assert.ok(Math.abs(exactPass.windows[1].usedPercent - (100 - (112 / 120) * 100)) < 1e-9);

assert.equal(
  usage.resolveRouterPlusSessionCookie(
    { ...isolatedEnv, ROUTERPLUS_SESSION_COOKIE: "a=b" },
    "/nonexistent",
  ),
  "a=b",
);
const sessionTmp = tempDir("rp-session-");
try {
  const sessionFile = path.join(sessionTmp.dir, "session.json");
  writeFileSync(sessionFile, JSON.stringify({ cookie: "file=cookie" }));
  assert.equal(usage.resolveRouterPlusSessionCookie(isolatedEnv, "/nonexistent", sessionFile), "file=cookie");
} finally {
  sessionTmp.cleanup();
}

// --- management key activity path -----------------------------------------
assert.equal(
  usage.resolveRouterPlusManagementKey(
    { ...isolatedEnv, ROUTERPLUS_MANAGEMENT_KEY: "tm_mk_test" },
    "/nonexistent",
  ),
  "tm_mk_test",
);
assert.deepEqual(
  usage.resolveRouterPlusPassConfig({
    ...isolatedEnv,
    ROUTERPLUS_PASS_RENEWAL_DAY: "26",
    ROUTERPLUS_PASS_ALLOWANCE_USD: "312",
    ROUTERPLUS_PASS_PLAN: "Pass Plus",
  }),
  { renewalDay: 26, allowanceUsd: 312, planName: "Pass Plus" },
);
assert.equal(usage.passPeriodStart(now, 26).toISOString().slice(0, 10), "2026-12-26");
assert.equal(
  usage.passPeriodStart(Date.parse("2027-01-10T00:00:00Z"), 26).toISOString().slice(0, 10),
  "2026-12-26",
);
assert.equal(
  usage.passPeriodStart(Date.parse("2027-01-26T00:00:00Z"), 26).toISOString().slice(0, 10),
  "2027-01-26",
);
assert.equal(usage.nextRenewalDate(now, 26).toISOString().slice(0, 10), "2027-01-26");

const activityPayload = {
  data: [
    { date: "2026-12-26", input_tokens: 1_000_000, cached_input_tokens: 800_000, output_tokens: 100_000 },
    { date: "2026-12-27", input_tokens: 2_000_000, cached_input_tokens: 1_500_000, output_tokens: 200_000 },
  ],
};
const activityCalls = [];
const activityFetch = async (url, init) => {
  activityCalls.push({ url: String(url), auth: init.headers.authorization });
  return { ok: true, status: 200, json: async () => activityPayload };
};
const activityPass = await usage.fetchRouterPlusActivityPassUsage({
  fetchImpl: activityFetch,
  env: {
    ...isolatedEnv,
    ROUTERPLUS_MANAGEMENT_KEY: "tm_mk_test",
    ROUTERPLUS_PASS_RENEWAL_DAY: "26",
    ROUTERPLUS_PASS_ALLOWANCE_USD: "312",
    ROUTERPLUS_PASS_PLAN: "Pass Plus",
  },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(activityCalls.length, 1);
assert.ok(
  activityCalls[0].url.includes(
    "/v1/activity?group_by=day&from=2026-12-26&to=2026-12-28&model=deepseek%2Fdeepseek-v4.1-flash-1214",
  ),
);
assert.equal(activityCalls[0].auth, "Bearer tm_mk_test");
assert.equal(activityPass.planName, "Pass Plus");
assert.equal(activityPass.allowanceUsd, 312);
assert.equal(activityPass.renews, "January 26");
assert.ok(Math.abs(activityPass.usedUsd - 0.5838) < 1e-9);

const preferCalls = [];
const preferFetch = async (url, init) => {
  preferCalls.push({ url: String(url), auth: init.headers.authorization });
  if (String(url).endsWith("/usage")) {
    return { ok: true, status: 200, json: async () => passPayload };
  }
  if (String(url).includes("/v1/activity")) {
    return { ok: true, status: 200, json: async () => activityPayload };
  }
  return { ok: true, status: 200, text: async () => passHtml };
};
const preferred = await usage.fetchRouterPlusUsage({
  fetchImpl: preferFetch,
  env: {
    ...isolatedEnv,
    ROUTERPLUS_API_KEY: "test-key",
    ROUTERPLUS_MANAGEMENT_KEY: "tm_mk_test",
    ROUTERPLUS_SESSION_COOKIE: "session=abc",
    ROUTERPLUS_PASS_RENEWAL_DAY: "26",
    ROUTERPLUS_PASS_ALLOWANCE_USD: "312",
    ROUTERPLUS_PASS_PLAN: "Pass Plus",
  },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(preferCalls.length, 2);
assert.equal(preferCalls[0].url, "https://api.routerplus.com/v1/usage");
assert.ok(preferCalls[1].url.includes("/v1/activity"));
assert.equal(preferred.plan, "Pass Plus · $0.58 of $312 · renews January 26");
assert.equal(preferred.windows[0].label, "Pass $0.58");

// --- credit parsing --------------------------------------------------------
const creditPayload = {
  balance_usd: 0.98971,
  credited_usd: 1.0,
  spent_usd: 0.01029,
  recent_attempts: [],
};
const credit = usage.parseRouterPlusUsage(creditPayload, now, {
  env: {},
  observed: { maxRpm: 0, maxTpm: 0 },
  headers: undefined,
});
assert.equal(credit.plan, "Credit");
assert.equal(credit.windows[0].label, "Credit");
assert.ok(Math.abs(credit.windows[0].usedPercent - 1.029) < 0.001);
assert.equal(credit.credits.balance, "0.99");

// --- pass plan inference ---------------------------------------------------
assert.equal(usage.inferPassPlan({}, { maxRpm: 0, maxTpm: 0 }).id, "pass");
assert.equal(usage.inferPassPlan({}, { maxRpm: 61, maxTpm: 0 }).id, "plus");
assert.equal(usage.inferPassPlan({}, { maxRpm: 121, maxTpm: 0 }).id, "max");
assert.equal(usage.inferPassPlan({ ROUTERPLUS_PASS_PLAN: "max" }, { maxRpm: 0, maxTpm: 0 }).id, "max");
assert.equal(
  usage.inferPassPlan({ ROUTERPLUS_PASS_ALLOWANCE_USD: "300" }, { maxRpm: 61, maxTpm: 0 }).allowanceUsd,
  300,
);

// --- response header capture ----------------------------------------------
usage.resetRouterPlusUsageState();
usage.recordRouterPlusHeaders(
  {
    "x-tm-provider": "routerplus",
    "x-tm-remaining-rpm": "112",
    "x-tm-remaining-tpm": "11103699",
  },
  now,
);
let state = usage.routerPlusHeaderState();
assert.equal(state.last.remainingRpm, 112);
assert.equal(state.last.remainingTpm, 11_103_699);
assert.equal(state.maxRpm, 112);
usage.recordRouterPlusHeaders({ "x-tm-provider": "other", "x-tm-remaining-rpm": "999" }, now + 1);
assert.equal(usage.routerPlusHeaderState().last.remainingRpm, 112);
usage.recordRouterPlusHeaders({ "x-tm-remaining-rpm": "50" }, now + 2);
state = usage.routerPlusHeaderState();
assert.equal(state.last.remainingRpm, 50);
assert.equal(state.maxRpm, 112);

// --- fetching --------------------------------------------------------------
const calls = [];
const fakeFetch = async (url, init) => {
  calls.push({ url: String(url), auth: init.headers.authorization });
  return { ok: true, status: 200, json: async () => creditPayload };
};
const fetched = await usage.fetchRouterPlusUsage({
  fetchImpl: fakeFetch,
  env: { ...isolatedEnv, ROUTERPLUS_API_KEY: "test-key" },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(calls[0].url, "https://api.routerplus.com/v1/usage");
assert.equal(calls[0].auth, "Bearer test-key");
assert.equal(fetched.plan, "Credit");

const passCalls = [];
const passFetch = async (url, init) => {
  passCalls.push({ url: String(url), cookie: init.headers.cookie });
  if (String(url).endsWith("/usage")) {
    return { ok: true, status: 200, json: async () => passPayload };
  }
  return { ok: true, status: 200, text: async () => passHtml };
};
const exactFetched = await usage.fetchRouterPlusUsage({
  fetchImpl: passFetch,
  env: { ...isolatedEnv, ROUTERPLUS_API_KEY: "test-key", ROUTERPLUS_SESSION_COOKIE: "session=abc" },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(passCalls.length, 2);
assert.equal(passCalls[0].url, "https://api.routerplus.com/v1/usage");
assert.equal(passCalls[1].url, "https://app.routerplus.com/console/pass");
assert.equal(passCalls[1].cookie, "session=abc");
assert.equal(exactFetched.plan, "Pass Plus · $14.06 of $312 · renews January 26 for $10");
assert.equal(exactFetched.windows[0].label, "Pass $14.06");

const creditCalls = [];
const creditFetch = async (url) => {
  creditCalls.push(String(url));
  return { ok: true, status: 200, json: async () => creditPayload };
};
const creditFetched = await usage.fetchRouterPlusUsage({
  fetchImpl: creditFetch,
  env: { ...isolatedEnv, ROUTERPLUS_API_KEY: "test-key", ROUTERPLUS_SESSION_COOKIE: "session=abc" },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(creditCalls.length, 1);
assert.equal(creditFetched.plan, "Credit");

const expired = await usage.fetchRouterPlusUsage({
  fetchImpl: async () => ({ ok: false, status: 401, json: async () => ({}) }),
  env: { ...isolatedEnv, ROUTERPLUS_API_KEY: "test-key" },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(expired.error, "auth-expired");

const noAuth = await usage.fetchRouterPlusUsage({
  env: { ...isolatedEnv },
  now: () => now,
  agentDir: "/nonexistent",
});
assert.equal(noAuth.error, "no-auth");

// --- runtime registration in the footer's usage fetcher --------------------
usage.resetRouterPlusUsageState();
const patched = await usage.patchFooterUsageProvider(fakeFetch, {
  ...isolatedEnv,
  ROUTERPLUS_API_KEY: "test-key",
  PI_CODING_AGENT_DIR: agentDir,
});
assert.equal(patched, true);
const dispatch = await import(
  new URL(
    "../npm/node_modules/@juanbenjumea/pi-dynamic-footer/node_modules/@juanbenjumea/pi-provider-usage-fetcher/dist/lib/provider/dispatch.js",
    import.meta.url,
  )
);
assert.equal(dispatch.detectProvider("routerplus"), "routerplus");
const fromFooter = await dispatch.fetchProviderUsage("routerplus");
assert.equal(fromFooter.provider, "routerplus");
assert.equal(fromFooter.plan, "Credit");

// --- extension wiring ------------------------------------------------------
const harness = makePiHarness();
const ctx = makeCtx();
const extension = usage.createRouterPlusUsageExtension({
  fetch: fakeFetch,
  env: { ...isolatedEnv, ROUTERPLUS_API_KEY: "test-key", PI_CODING_AGENT_DIR: agentDir },
  now: () => now,
  agentDir,
});
await extension(harness.pi);
await harness.drive(
  "after_provider_response",
  {
    status: 200,
    headers: {
      "x-tm-provider": "routerplus",
      "x-tm-remaining-rpm": "100",
      "x-tm-remaining-tpm": "10000000",
    },
  },
  ctx,
);
assert.equal(usage.routerPlusHeaderState().last.remainingRpm, 100);
await harness.runCommand("routerplus-usage", "", ctx);
assert.equal(ctx.ui.notifications.length, 1);
assert.ok(ctx.ui.notifications[0].message.includes("RouterPlus"));
assert.ok(ctx.ui.notifications[0].message.includes("Remaining RPM: 100"));

console.log("routerplus-usage: all checks passed");
