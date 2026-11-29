import { readFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";

// Keep regression coverage while the .disabled suffix prevents Pi discovery:
// the extension is retired while transparent-compact owns compaction, but it
// should still be correct if it is ever re-enabled.
// This source has only node: and type imports, so a data URL needs no resolver.
const source = readFileSync(new URL("./continue-after-compaction.ts.disabled", import.meta.url), "utf8");
const javascript = stripTypeScriptTypes(source);
export const continueAfterCompactionModule = await import(
  `data:text/javascript;base64,${Buffer.from(javascript).toString("base64")}`
);
