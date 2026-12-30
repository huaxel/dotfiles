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

const tmp = fs.mkdtempSync(join(os.tmpdir(), "fireworks-provider-"));
try {
  assert.equal(fireworks.nexusLauncher(tmp), undefined, "no launcher yet");
  assert.equal(fireworks.nexusKeyCommand(tmp), undefined, "no command without launcher");

  const bin = join(tmp, ".local", "bin");
  fs.mkdirSync(bin, { recursive: true });
  const launcher = join(bin, "nexus");
  fs.writeFileSync(launcher, "#!/bin/sh\nexit 0\n", { mode: 0o755 });

  assert.equal(fireworks.nexusLauncher(tmp), launcher);
  assert.equal(fireworks.nexusKeyCommand(tmp), `!${JSON.stringify(launcher)} key export`);

  // Without the launcher, the extension must not override the built-in provider.
  const previousHome = process.env.HOME;
  try {
    process.env.HOME = join(tmp, "empty");
    let calls = 0;
    fireworks.default({
      registerProvider() {
        calls += 1;
      },
    });
    assert.equal(calls, 0, "not registered without nexus");

    process.env.HOME = tmp;
    let registered;
    fireworks.default({
      registerProvider(id, config) {
        registered = { id, config };
      },
    });
    assert.equal(registered.id, "fireworks");
    assert.deepEqual(registered.config, { apiKey: fireworks.nexusKeyCommand(tmp) });
  } finally {
    process.env.HOME = previousHome;
  }
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}

console.log("fireworks extension: ok");
