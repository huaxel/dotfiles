// Metadata checks for the Fireworks (Nexus) provider extension.
// Run from the repo root: node pi/agent/extensions/fireworks.test.mjs
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import { registerHooks } from "node:module";
import { join } from "node:path";
import { resolve } from "./pi-resolve-hook.mjs";

registerHooks({ resolve });

const fireworks = await import(new URL("./providers/fireworks.ts", import.meta.url));

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const tmp = fs.mkdtempSync(join(os.tmpdir(), "fireworks-provider-"));
try {
  // --- launcher detection and the command Pi runs -------------------------
  assert.equal(fireworks.nexusLauncher(tmp), undefined, "no launcher yet");
  assert.equal(fireworks.nexusKeyCommand(tmp), undefined, "no command without launcher");

  const bin = join(tmp, ".local", "bin");
  fs.mkdirSync(bin, { recursive: true });
  const launcher = join(bin, "nexus");
  fs.writeFileSync(launcher, "#!/bin/sh\nexit 0\n", { mode: 0o755 });

  assert.equal(fireworks.nexusLauncher(tmp), launcher);
  assert.equal(
    fireworks.nexusKeyCommand(tmp),
    `!${JSON.stringify(launcher)} key export --stored-only`,
    "runs the stored-only export, which never repairs deps inside a request",
  );

  // --- expiry state -------------------------------------------------------
  const stateFile = join(tmp, ".nexus", "minted-key.json");
  fs.mkdirSync(join(tmp, ".nexus"), { recursive: true });
  assert.equal(fireworks.readKeyExpiry(tmp), undefined, "no state file");

  fs.writeFileSync(stateFile, "not json");
  assert.equal(fireworks.readKeyExpiry(tmp), undefined, "unparseable state file");

  fs.writeFileSync(stateFile, JSON.stringify({ expiresAt: "soon" }));
  assert.equal(fireworks.readKeyExpiry(tmp), undefined, "unparseable date");

  const inSixDays = new Date(Date.now() + 6 * DAY);
  fs.writeFileSync(stateFile, JSON.stringify({ keyId: "k", expiresAt: inSixDays.toISOString() }));
  assert.equal(fireworks.readKeyExpiry(tmp)?.toISOString(), inSixDays.toISOString());

  const now = Date.parse("2026-12-30T00:00:00Z");
  assert.equal(fireworks.expiryWarning(undefined, now), undefined, "no expiry known");
  assert.equal(
    fireworks.expiryWarning(new Date(now + 7 * DAY), now),
    undefined,
    "a week out is not worth a notice",
  );
  assert.match(
    fireworks.expiryWarning(new Date(now + 5 * HOUR), now) ?? "",
    /expires in 5h/,
    "short notice before expiry",
  );
  assert.match(
    fireworks.expiryWarning(new Date(now + DAY), now) ?? "",
    /expires in 24h/,
    "day-scale notice",
  );
  assert.match(
    fireworks.expiryWarning(new Date(now - HOUR), now) ?? "",
    /has expired/,
    "expired key says so",
  );

  // --- registration and the session-start notice --------------------------
  const previousHome = process.env.HOME;
  try {
    process.env.HOME = join(tmp, "empty");
    let calls = 0;
    fireworks.default({
      registerProvider() {
        calls += 1;
      },
      on() {
        throw new Error("no handlers without nexus");
      },
    });
    assert.equal(calls, 0, "not registered without nexus");

    process.env.HOME = tmp;
    fs.writeFileSync(stateFile, JSON.stringify({ expiresAt: new Date(Date.now() + 7 * DAY).toISOString() }));
    const handlers = new Map();
    let registered;
    fireworks.default({
      registerProvider(id, config) {
        registered = { id, config };
      },
      on(event, handler) {
        handlers.set(event, handler);
      },
    });
    assert.equal(registered.id, "fireworks");
    assert.deepEqual(registered.config, { apiKey: fireworks.nexusKeyCommand(tmp) });

    const notifications = [];
    const ctx = { ui: { notify: (message, level) => notifications.push({ message, level }) } };
    handlers.get("session_start")({}, ctx);
    assert.deepEqual(notifications, [], "quiet while the key is fresh");

    fs.writeFileSync(stateFile, JSON.stringify({ expiresAt: new Date(Date.now() - HOUR).toISOString() }));
    handlers.get("session_start")({}, ctx);
    assert.equal(notifications.length, 1, "one notice once the key lapses");
    assert.equal(notifications[0].level, "warning");
    assert.match(notifications[0].message, /nexus login/);
  } finally {
    process.env.HOME = previousHome;
  }
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}

console.log("fireworks extension: ok");
