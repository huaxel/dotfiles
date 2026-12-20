#!/usr/bin/env node
// Minimal OpenDesign Router example: the OpenAI chat-completions shape over plain
// fetch, so it runs from a fresh checkout with no install step.
//
//   node scripts/opendesign-chat.mjs "Say hello from OpenDesign."
//
// The key comes from OPENDESIGN_API_KEY, or from the credential `/login opendesign`
// stored in Pi's auth.json. The model comes from OPENDESIGN_MODEL and defaults to
// the one the provider registers by default.

import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const BASE_URL = "https://amr-link.open-design.ai/v1";
const DEFAULT_MODEL = "deepseek-v4.1-flash";

/** Pi's stored credential for the provider, if this machine has one. */
function storedKey() {
  const agentDir = process.env.PI_CODING_AGENT_DIR || join(homedir(), ".pi", "agent");
  try {
    const credential = JSON.parse(readFileSync(join(agentDir, "auth.json"), "utf8")).opendesign;
    const value = credential?.key ?? credential?.access;
    return typeof value === "string" && value.trim() ? value.trim() : undefined;
  } catch {
    return undefined;
  }
}

const apiKey = process.env.OPENDESIGN_API_KEY?.trim() || storedKey();
const model = process.env.OPENDESIGN_MODEL?.trim() || DEFAULT_MODEL;
const prompt = process.argv.slice(2).join(" ") || "Reply with a short greeting.";

if (!apiKey) {
  console.error("No OpenDesign key: run `/login opendesign` in Pi, or set OPENDESIGN_API_KEY.");
  process.exit(1);
}

try {
  const response = await fetch(`${BASE_URL}/chat/completions`, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${apiKey}` },
    body: JSON.stringify({ model, messages: [{ role: "user", content: prompt }] }),
  });
  const body = await response.text();
  if (!response.ok) {
    console.error(`HTTP ${response.status} for ${model}: ${body.slice(0, 400)}`);
    process.exit(1);
  }
  const content = JSON.parse(body).choices?.[0]?.message?.content;
  if (typeof content !== "string" || !content.trim()) {
    console.error(`OpenDesign returned no message content: ${body.slice(0, 400)}`);
    process.exit(1);
  }
  console.log(content);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
