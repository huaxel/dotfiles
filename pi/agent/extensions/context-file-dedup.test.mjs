import assert from "node:assert/strict";
import { mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import contextFileDedup from "./context-file-dedup.ts";

function apply(contextFiles) {
  const systemPromptOptions = { contextFiles, appendSystemPrompt: "Pi-specific policy" };
  contextFileDedup({ on(event, handler) {
    assert.equal(event, "before_agent_start");
    handler({ systemPromptOptions });
  } });
  assert.equal(systemPromptOptions.appendSystemPrompt, "Pi-specific policy");
  return systemPromptOptions.contextFiles;
}

test("deduplicates symlinked policy text while preserving distinct scope and order", () => {
  const dir = mkdtempSync(join(tmpdir(), "pi-context-file-dedup-"));
  try {
    const shared = join(dir, "shared.md");
    const alias = join(dir, "alias.md");
    const project = join(dir, "project.md");
    writeFileSync(shared, "policy");
    writeFileSync(project, "policy");
    symlinkSync(shared, alias, "file");
    const global = { path: alias, content: "policy" };
    const unrelated = { path: project, content: "policy" };
    const duplicate = { path: shared, content: "policy" };
    const otherSnapshot = { path: shared, content: "updated policy" };
    const missing = { path: join(dir, "unavailable.md"), content: "keep loaded instructions" };
    const input = [global, unrelated, duplicate, otherSnapshot, missing];
    const output = apply(input);
    assert.deepEqual(output, [global, unrelated, otherSnapshot, missing]);
    assert.equal(input.length, 5);
    assert.equal(apply(output), output);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
