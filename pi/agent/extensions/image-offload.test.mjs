// Behavioral tests for image-offload.ts.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";
import { makeCtx, makePiHarness, tempDir } from "./pi-test-harness.mjs";
import imageOffload, { storeDir } from "./image-offload.ts";

const PNG = Buffer.concat([
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
  Buffer.from("offload-test-image"),
]);
const PNG_B64 = PNG.toString("base64");
const PNG_SHA = createHash("sha256").update(PNG).digest("hex");
const PNG_MARKER = `[pi-image sha256=${PNG_SHA} mime=image/png bytes=${PNG.length}]`;

function setup() {
  const tmp = tempDir("pi-image-offload-");
  const previousSessionDir = process.env.PI_CODING_AGENT_SESSION_DIR;
  process.env.PI_CODING_AGENT_SESSION_DIR = tmp.dir;
  const harness = makePiHarness();
  imageOffload(harness.pi);
  return {
    ...harness,
    ctx: makeCtx(),
    dir: tmp.dir,
    store: join(tmp.dir, "pi-images"),
    cleanup() {
      if (previousSessionDir === undefined) delete process.env.PI_CODING_AGENT_SESSION_DIR;
      else process.env.PI_CODING_AGENT_SESSION_DIR = previousSessionDir;
      tmp.cleanup();
    },
  };
}

test("storeDir follows the session directory environment", () => {
  const tmp = tempDir("pi-image-store-");
  const previous = process.env.PI_CODING_AGENT_SESSION_DIR;
  try {
    process.env.PI_CODING_AGENT_SESSION_DIR = tmp.dir;
    assert.equal(storeDir(), join(tmp.dir, "pi-images"));
  } finally {
    if (previous === undefined) delete process.env.PI_CODING_AGENT_SESSION_DIR;
    else process.env.PI_CODING_AGENT_SESSION_DIR = previous;
    tmp.cleanup();
  }
});

test("message_end offloads images to markers and stores each blob once", async () => {
  const h = setup();
  try {
    const image = { type: "image", data: PNG_B64, mimeType: "image/png" };
    const message = {
      role: "user",
      content: [{ type: "text", text: "look" }, image, { ...image }],
      timestamp: 1,
    };
    const [result] = await h.drive("message_end", { type: "message_end", message }, h.ctx);
    assert.ok(result?.message, "message_end returned a replacement");
    assert.equal(result.message.role, "user");
    assert.deepEqual(result.message.content, [
      { type: "text", text: "look" },
      { type: "text", text: PNG_MARKER },
      { type: "text", text: PNG_MARKER },
    ]);
    assert.equal(message.content[1].type, "image", "original message is not mutated");
    assert.deepEqual(readFileSync(join(h.store, `${PNG_SHA}.png`)), PNG);
    assert.deepEqual(
      readdirSync(h.store).filter((name) => !name.startsWith(".")),
      [`${PNG_SHA}.png`],
    );
  } finally {
    h.cleanup();
  }
});

test("message_end preserves tool and custom message roles and leaves non-images alone", async () => {
  const h = setup();
  try {
    const toolResult = {
      role: "toolResult",
      toolCallId: "t1",
      toolName: "read",
      content: [{ type: "image", data: PNG_B64, mimeType: "image/png" }],
      isError: false,
      timestamp: 1,
    };
    const [toolOut] = await h.drive("message_end", { type: "message_end", message: toolResult }, h.ctx);
    assert.equal(toolOut.message.role, "toolResult");
    assert.equal(toolOut.message.toolCallId, "t1");
    assert.equal(toolOut.message.content[0].text, PNG_MARKER);

    const assistant = { role: "assistant", content: [{ type: "text", text: "done" }] };
    const out = await h.drive("message_end", { type: "message_end", message: assistant }, h.ctx);
    assert.equal(out.length, 0, "text-only message is unchanged");
  } finally {
    h.cleanup();
  }
});

test("message_end sniffs missing mime types and skips undecodable images", async () => {
  const h = setup();
  try {
    const sniffed = {
      role: "user",
      content: [{ type: "image", data: PNG_B64 }],
      timestamp: 1,
    };
    const [result] = await h.drive("message_end", { type: "message_end", message: sniffed }, h.ctx);
    assert.equal(result.message.content[0].text, PNG_MARKER);
    assert.deepEqual(readFileSync(join(h.store, `${PNG_SHA}.png`)), PNG);

    const bad = {
      role: "user",
      content: [{ type: "image", data: "not base64!", mimeType: "image/png" }],
      timestamp: 1,
    };
    const out = await h.drive("message_end", { type: "message_end", message: bad }, h.ctx);
    assert.equal(out.length, 0, "invalid base64 is left inline");
  } finally {
    h.cleanup();
  }
});

test("context rehydrates markers in every message role before a request", async () => {
  const h = setup();
  try {
    mkdirSync(h.store, { recursive: true });
    writeFileSync(join(h.store, `${PNG_SHA}.png`), PNG);
    const messages = [
      {
        role: "user",
        content: [
          { type: "text", text: "before" },
          { type: "text", text: PNG_MARKER },
          { type: "text", text: "after" },
        ],
      },
      {
        role: "toolResult",
        toolCallId: "t1",
        toolName: "read",
        content: [{ type: "text", text: PNG_MARKER }],
        isError: false,
        timestamp: 1,
      },
      {
        role: "custom",
        customType: "note",
        content: [{ type: "text", text: PNG_MARKER }],
        display: false,
        timestamp: 1,
      },
      { role: "user", content: "plain string" },
    ];
    const [result] = await h.drive("context", { type: "context", messages }, h.ctx);
    assert.ok(result?.messages, "context returned modified messages");
    assert.deepEqual(result.messages[0].content[1], {
      type: "image",
      data: PNG_B64,
      mimeType: "image/png",
    });
    assert.equal(result.messages[0].content[0].text, "before");
    assert.equal(result.messages[0].content[2].text, "after");
    assert.deepEqual(result.messages[1].content[0], {
      type: "image",
      data: PNG_B64,
      mimeType: "image/png",
    });
    assert.deepEqual(result.messages[2].content[0], {
      type: "image",
      data: PNG_B64,
      mimeType: "image/png",
    });
    assert.equal(result.messages[3], messages[3]);
  } finally {
    h.cleanup();
  }
});

test("offload then rehydrate round-trips the original bytes", async () => {
  const h = setup();
  try {
    const message = {
      role: "user",
      content: [{ type: "image", data: PNG_B64, mimeType: "image/png" }],
      timestamp: 1,
    };
    const [offloaded] = await h.drive("message_end", { type: "message_end", message }, h.ctx);
    const [restored] = await h.drive(
      "context",
      { type: "context", messages: [offloaded.message] },
      h.ctx,
    );
    assert.deepEqual(restored.messages[0].content[0], {
      type: "image",
      data: PNG_B64,
      mimeType: "image/png",
    });
  } finally {
    h.cleanup();
  }
});

test("missing blobs and invalid markers stay text and warn once", async () => {
  const h = setup();
  try {
    const missingSha = "0".repeat(64);
    const missingMarker = `[pi-image sha256=${missingSha} mime=image/png bytes=10]`;
    const messages = [
      { role: "user", content: [{ type: "text", text: missingMarker }] },
      { role: "user", content: [{ type: "text", text: "[pi-image sha256=bad]" }] },
    ];
    await h.drive("context", { type: "context", messages }, h.ctx);
    assert.equal(messages[0].content[0].type, "text", "missing blob stays text");
    assert.equal(messages[1].content[0].text, "[pi-image sha256=bad]", "unmatched marker stays text");
    assert.equal(h.ctx.ui.notifications.length, 1, "missing blob warns once");
    assert.match(h.ctx.ui.notifications[0].message, /image-offload/);

    await h.drive("context", { type: "context", messages }, h.ctx);
    assert.equal(h.ctx.ui.notifications.length, 1, "second request does not repeat the warning");
  } finally {
    h.cleanup();
  }
});

test("context returns no replacement when there are no markers", async () => {
  const h = setup();
  try {
    const out = await h.drive(
      "context",
      { type: "context", messages: [{ role: "user", content: "hello" }] },
      h.ctx,
    );
    assert.equal(out.length, 0);
  } finally {
    h.cleanup();
  }
});
