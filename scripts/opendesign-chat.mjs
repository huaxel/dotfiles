#!/usr/bin/env node
import OpenAI from "openai";

const baseURL = "https://amr-link.open-design.ai/v1";
const apiKey = process.env.OPENDESIGN_API_KEY?.trim();
const model = process.env.OPENDESIGN_MODEL?.trim();

if (!apiKey) {
  console.error("Set OPENDESIGN_API_KEY before running this example.");
  process.exit(1);
}
if (!model) {
  console.error("Set OPENDESIGN_MODEL to a model ID from https://router.open-design.ai/models/");
  process.exit(1);
}

const client = new OpenAI({ baseURL, apiKey });
const prompt = process.argv.slice(2).join(" ") || "Reply with a short greeting.";

try {
  const completion = await client.chat.completions.create({
    model,
    messages: [{ role: "user", content: prompt }],
  });
  const text = completion.choices[0]?.message?.content;
  if (!text) {
    console.error("OpenDesign returned no message content.");
    process.exit(1);
  }
  console.log(text);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
