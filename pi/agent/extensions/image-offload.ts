import { createHash, randomUUID } from "node:crypto";
import {
  closeSync,
  fsyncSync,
  mkdirSync,
  openSync,
  readFileSync,
  renameSync,
  statSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Keep the marker format, extensions and store layout in sync with
// scripts/pi-image-offload.py, which rewrites existing session files.

export const MARKER_RE = /^\[pi-image sha256=([a-f0-9]{64}) mime=([^\s\]]+) bytes=(\d+)\]$/;
const MIME_RE = /^image\/[a-z0-9.+-]+$/;
const BASE64_RE = /^[A-Za-z0-9+/]*={0,2}$/;
const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const JPEG_SIGNATURE = Buffer.from([0xff, 0xd8, 0xff]);
const IMAGE_EXTENSIONS: Record<string, string> = {
  "image/png": "png",
  "image/jpeg": "jpg",
  "image/jpg": "jpg",
  "image/webp": "webp",
  "image/gif": "gif",
  "image/bmp": "bmp",
  "image/svg+xml": "svg",
};
const SVG_RE = /^\s*<svg/;
const BLOB_CACHE_LIMIT = 64;

type JsonRecord = Record<string, unknown>;

interface OffloadRef {
  sha: string;
  raw: Buffer;
  mime: string;
}

interface CachedBlob {
  data: string;
  size: number;
}

const blobCache = new Map<string, CachedBlob>();

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function extensionForMime(mime: string): string {
  const normalized = mime.split(";", 1)[0].trim().toLowerCase();
  return IMAGE_EXTENSIONS[normalized] ?? "img";
}

export function sniffMime(raw: Buffer): string | null {
  if (raw.length >= 8 && raw.subarray(0, 8).equals(PNG_SIGNATURE)) return "image/png";
  if (raw.length >= 3 && raw.subarray(0, 3).equals(JPEG_SIGNATURE)) return "image/jpeg";
  if (raw.length >= 6) {
    const head = raw.subarray(0, 6).toString("latin1");
    if (head === "GIF87a" || head === "GIF89a") return "image/gif";
  }
  if (
    raw.length >= 12 &&
    raw.subarray(0, 4).toString("latin1") === "RIFF" &&
    raw.subarray(8, 12).toString("latin1") === "WEBP"
  ) {
    return "image/webp";
  }
  if (raw.length >= 2 && raw[0] === 0x42 && raw[1] === 0x4d) return "image/bmp";
  const head = raw.subarray(0, 512);
  if (SVG_RE.test(head.toString("utf8")) || head.includes(Buffer.from("<svg"))) return "image/svg+xml";
  return null;
}

export function decodeBase64Strict(data: string): Buffer | null {
  if (!data || data.length % 4 !== 0 || !BASE64_RE.test(data) || /\s/.test(data)) return null;
  const raw = Buffer.from(data, "base64");
  return raw.length > 0 ? raw : null;
}

function refFor(data: string, mimeType: string | undefined): OffloadRef | null {
  const raw = decodeBase64Strict(data);
  if (raw === null) return null;
  let mime = (mimeType ?? "").split(";", 1)[0].trim().toLowerCase();
  if (!MIME_RE.test(mime)) {
    const sniffed = sniffMime(raw);
    if (sniffed === null) return null;
    mime = sniffed;
  }
  const sha = createHash("sha256").update(raw).digest("hex");
  return { sha, raw, mime };
}

export function markerFor(sha: string, mime: string, size: number): string {
  return `[pi-image sha256=${sha} mime=${mime} bytes=${size}]`;
}

function blobPath(store: string, sha: string, mime: string): string {
  return path.join(store, `${sha}.${extensionForMime(mime)}`);
}

export function storeDir(): string {
  const sessionRoot = process.env.PI_CODING_AGENT_SESSION_DIR?.trim();
  const agentDir = process.env.PI_CODING_AGENT_DIR?.trim() || path.join(os.homedir(), ".pi", "agent");
  return path.join(sessionRoot || path.join(agentDir, "sessions"), "pi-images");
}

function ensureBlob(store: string, sha: string, raw: Buffer, mime: string): string {
  const target = blobPath(store, sha, mime);
  try {
    if (statSync(target).size === raw.length) return target;
  } catch {
    // The blob does not exist yet.
  }
  mkdirSync(store, { recursive: true, mode: 0o700 });
  const tmp = path.join(store, `.${sha}.${process.pid}.${randomUUID()}.tmp`);
  const fd = openSync(tmp, "wx", 0o600);
  try {
    try {
      writeFileSync(fd, raw);
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameSync(tmp, target);
  } catch (err) {
    try {
      unlinkSync(tmp);
    } catch {
      // Best-effort cleanup; the original error is more useful.
    }
    throw err;
  }
  if (statSync(target).size !== raw.length) throw new Error(`stored blob ${target} has wrong size`);
  return target;
}

export function offloadMessage(message: unknown, store: string): JsonRecord | null {
  if (!isRecord(message) || !Array.isArray(message.content)) return null;
  let changed = false;
  const content = message.content.map((block) => {
    if (!isRecord(block) || block.type !== "image" || typeof block.data !== "string") return block;
    const ref = refFor(block.data, typeof block.mimeType === "string" ? block.mimeType : undefined);
    if (ref === null) return block;
    ensureBlob(store, ref.sha, ref.raw, ref.mime);
    changed = true;
    return { type: "text", text: markerFor(ref.sha, ref.mime, ref.raw.length) };
  });
  if (!changed) return null;
  return { ...message, content };
}

function cacheBlob(key: string, value: CachedBlob): void {
  blobCache.delete(key);
  blobCache.set(key, value);
  while (blobCache.size > BLOB_CACHE_LIMIT) {
    const oldest = blobCache.keys().next().value;
    if (oldest === undefined) break;
    blobCache.delete(oldest);
  }
}

function loadBlobBase64(blob: string, expectedSize: number): string {
  const cached = blobCache.get(blob);
  if (cached && cached.size === expectedSize) {
    cacheBlob(blob, cached);
    return cached.data;
  }
  const stats = statSync(blob);
  if (!stats.isFile()) throw new Error(`${blob} is not a file`);
  if (stats.size !== expectedSize) {
    throw new Error(`${blob} has ${stats.size} bytes, marker says ${expectedSize}`);
  }
  const data = readFileSync(blob).toString("base64");
  cacheBlob(blob, { data, size: expectedSize });
  return data;
}

function rehydrateContent(
  content: readonly unknown[],
  store: string,
  onMissing?: (marker: string, reason: string) => void,
): { content: unknown[]; changed: boolean } {
  let changed = false;
  const out = content.map((block) => {
    if (!isRecord(block) || block.type !== "text" || typeof block.text !== "string") return block;
    const match = MARKER_RE.exec(block.text);
    if (!match) return block;
    const sha = match[1];
    const mime = match[2];
    const size = Number(match[3]);
    if (!MIME_RE.test(mime) || !Number.isSafeInteger(size) || size <= 0) {
      onMissing?.(block.text, "invalid image marker");
      return block;
    }
    try {
      const data = loadBlobBase64(blobPath(store, sha, mime), size);
      changed = true;
      return { type: "image", data, mimeType: mime };
    } catch (err) {
      onMissing?.(block.text, err instanceof Error ? err.message : String(err));
      return block;
    }
  });
  return { content: out, changed };
}

export function rehydrateMessages(
  messages: readonly unknown[],
  store: string,
  onMissing?: (marker: string, reason: string) => void,
): { messages: unknown[]; changed: boolean } {
  let changed = false;
  const out = messages.map((message) => {
    if (!isRecord(message) || !Array.isArray(message.content)) return message;
    const result = rehydrateContent(message.content, store, onMissing);
    if (!result.changed) return message;
    changed = true;
    return { ...message, content: result.content };
  });
  return { messages: out, changed };
}

export default function imageOffload(pi: ExtensionAPI): void {
  const warned = new Set<string>();

  pi.on("session_start", () => {
    warned.clear();
  });

  pi.on("context", (event, ctx) => {
    const result = rehydrateMessages(event.messages, storeDir(), (marker, reason) => {
      if (warned.has(marker)) return;
      warned.add(marker);
      try {
        ctx.ui.notify(`image-offload: ${reason}; leaving marker as text`, "warning");
      } catch {
        // Notification is best-effort and must not break the model request.
      }
    });
    if (!result.changed) return;
    return { messages: result.messages as typeof event.messages };
  });

  pi.on("message_end", (event) => {
    const replacement = offloadMessage(event.message, storeDir());
    if (replacement === null) return;
    return { message: replacement as unknown as typeof event.message };
  });
}
