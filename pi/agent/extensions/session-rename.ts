import { execFile } from "node:child_process";
import { promisify } from "node:util";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const execFileAsync = promisify(execFile);

export const MAX_SESSION_NAME_LENGTH = 48;

const MAX_FIRST_MESSAGE_CHARS = 1_000;
const MAX_RECENT_MESSAGE_CHARS = 600;
const MAX_RECENT_MESSAGES = 8;
const RENAME_MAX_TOKENS = 1_024;
const RENAME_TIMEOUT_MS = 30_000;

export const RENAME_SYSTEM_PROMPT = `You name coding-agent sessions.

Return one lowercase hyphen-separated session name for the conversation's current focus.
Use 2-6 words, at most 48 characters.
Use plain text only: no quotes, no markdown, no punctuation.
Prefer a concrete task name like fix-auth-callback or debug-session-renaming.
When the recent conversation has moved to a new topic, name the current topic instead of the first one.`;

export interface RenameMessage {
  readonly role: "user" | "assistant";
  readonly text: string;
}

export interface RenameContext {
  readonly firstUser: string;
  readonly recent: readonly RenameMessage[];
}

type RenameOutcome = { readonly ok: true; readonly name: string } | { readonly ok: false; readonly error: string };

interface ChatMessage {
  readonly role?: unknown;
  readonly content?: unknown;
}

interface ModelResponse {
  readonly stopReason?: unknown;
  readonly errorMessage?: unknown;
  readonly content?: unknown;
}

interface RexLocation {
  readonly sessionId: string;
  readonly windowId: string;
}

interface RexRenameOutcome {
  readonly window: boolean;
  readonly session: boolean;
  readonly errors: string[];
}

function collapseWhitespace(text: string): string {
  return text.replace(/\s+/g, " ").trim();
}

function truncate(text: string, limit: number): string {
  return text.length > limit ? `${text.slice(0, limit)}...` : text;
}

function extractText(content: unknown): string {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";

  const parts: string[] = [];
  for (const block of content) {
    if (!block || typeof block !== "object") continue;
    const { type, text } = block as { type?: unknown; text?: unknown };
    if (type === "text" && typeof text === "string") parts.push(text);
  }
  return parts.join("\n");
}

function getSessionMessages(ctx: ExtensionContext): unknown[] {
  const manager = ctx.sessionManager as unknown as {
    buildSessionContext?: () => { messages?: unknown[] };
    getBranch?: () => unknown[];
  };

  try {
    const context = manager?.buildSessionContext?.();
    if (Array.isArray(context?.messages)) return context.messages;
  } catch {
    // Fall through to the branch entries.
  }

  try {
    const branch = manager?.getBranch?.();
    if (Array.isArray(branch)) {
      const messages: unknown[] = [];
      for (const entry of branch) {
        if (!entry || typeof entry !== "object") continue;
        const typed = entry as { type?: unknown; message?: unknown };
        if (typed.type === "message" && typed.message !== undefined) messages.push(typed.message);
      }
      return messages;
    }
  } catch {
    // Treat unreadable session state as having no conversation.
  }

  return [];
}

export function collectRenameContext(messages: readonly unknown[]): RenameContext | undefined {
  const entries: RenameMessage[] = [];

  for (const value of messages) {
    if (!value || typeof value !== "object") continue;
    const message = value as ChatMessage;
    if (message.role !== "user" && message.role !== "assistant") continue;

    const text = collapseWhitespace(extractText(message.content));
    if (!text) continue;

    entries.push({ role: message.role, text });
  }

  const firstUser = entries.find((entry) => entry.role === "user");
  if (!firstUser) return undefined;

  return {
    firstUser: truncate(firstUser.text, MAX_FIRST_MESSAGE_CHARS),
    recent: entries.slice(-MAX_RECENT_MESSAGES).map((entry) => ({
      role: entry.role,
      text: truncate(entry.text, MAX_RECENT_MESSAGE_CHARS),
    })),
  };
}

export function buildRenamePrompt(context: RenameContext): string {
  const recent = context.recent
    .map((entry) => `${entry.role === "user" ? "User" : "Assistant"}: ${entry.text}`)
    .join("\n");

  return [
    "## Session naming context",
    "",
    "First user message:",
    context.firstUser,
    "",
    "Recent conversation (oldest first):",
    recent || "(none)",
    "",
    "Return the session name now.",
  ].join("\n");
}

export function sanitizeSessionName(raw: string): string | undefined {
  const line = raw
    .split(/\r?\n/)
    .map((part) => part.trim())
    .filter((part) => part.length > 0 && !part.startsWith("```"))[0];
  if (!line) return undefined;

  const withoutLabel = line.replace(/^(?:session\s+)?(?:name|title)\s*[:=-]\s*/i, "");
  const normalized = withoutLabel
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .replace(/-+/g, "-");

  if (!normalized) return undefined;

  const name =
    normalized.length > MAX_SESSION_NAME_LENGTH
      ? normalized.slice(0, MAX_SESSION_NAME_LENGTH).replace(/-+$/g, "")
      : normalized;

  return name || undefined;
}

function getSessionId(ctx: ExtensionContext): string {
  try {
    const id = ctx.sessionManager?.getSessionId?.();
    if (typeof id === "string" && id.trim()) return id;
  } catch {
    // Fall through to a fresh id.
  }
  return globalThis.crypto.randomUUID();
}

async function generateSessionName(
  ctx: ExtensionContext,
  context: RenameContext,
  signal: AbortSignal,
): Promise<string> {
  const registry = ctx.modelRegistry;
  if (!registry || typeof registry.streamSimple !== "function") {
    throw new Error("model registry unavailable");
  }
  if (!ctx.model) throw new Error("no active model");

  // streamSimple, not complete: Pi routes a virtual model (a blended pool) to a
  // physical one for this "direct" naming call, while complete() would stream
  // the unrouted virtual id and fail with "must be routed before streaming".
  const response = (await registry
    .streamSimple(
      ctx.model,
      {
        systemPrompt: RENAME_SYSTEM_PROMPT,
        messages: [
          {
            role: "user",
            content: [{ type: "text", text: buildRenamePrompt(context) }],
            timestamp: Date.now(),
          },
        ],
      },
      {
        maxTokens: RENAME_MAX_TOKENS,
        maxRetries: 0,
        timeoutMs: RENAME_TIMEOUT_MS,
        cacheRetention: "none",
        sessionId: getSessionId(ctx),
        signal,
      },
    )
    .result()) as ModelResponse;

  if (typeof response?.stopReason === "string" && response.stopReason !== "stop") {
    const detail = typeof response.errorMessage === "string" ? response.errorMessage.trim() : "";
    throw new Error(detail || `rename model stopped with ${response.stopReason}`);
  }

  const name = sanitizeSessionName(extractText(response?.content));
  if (!name) throw new Error("rename model returned an empty name");
  return name;
}

function asRecord(value: unknown): Record<string, unknown> | undefined {
  if (!value || typeof value !== "object" || Array.isArray(value)) return undefined;
  return value as Record<string, unknown>;
}

function extractRexLocation(stdout: string): RexLocation | undefined {
  const parsed = asRecord(JSON.parse(stdout) as unknown);
  const sessionId = parsed?.["session_id"];
  const windowId = parsed?.["window_id"];
  if (typeof sessionId !== "string" || !sessionId.trim()) return undefined;
  if (typeof windowId !== "string" || !windowId.trim()) return undefined;
  return { sessionId, windowId };
}

async function getRexLocation(): Promise<RexLocation | undefined> {
  if (!process.env["REX_BLOCK"]?.trim()) return undefined;
  const { stdout } = await execFileAsync("rex", ["whoami", "--json"]);
  return extractRexLocation(stdout);
}

export function defaultRexWindowLabel(windowId: string): string | undefined {
  const compact = windowId.replace(/^window:/, "").replace(/-/g, "");
  if (compact.length < 8) return undefined;
  return `Window ${compact.slice(-8)}`;
}

export function isDefaultRexWindowLabel(windowId: string, label: string | undefined): boolean {
  const trimmed = label?.trim();
  if (!trimmed) return true;
  return trimmed === defaultRexWindowLabel(windowId);
}

async function getRexWindowLabel(windowId: string): Promise<string | undefined> {
  const { stdout } = await execFileAsync("rex", ["window", "inspect", windowId, "--json"]);
  const parsed = asRecord(JSON.parse(stdout) as unknown);
  const label = parsed?.["label"];
  return typeof label === "string" ? label : undefined;
}

async function renameRexTargets(name: string): Promise<RexRenameOutcome> {
  const errors: string[] = [];
  let window = false;
  let session = false;

  let location: RexLocation | undefined;
  try {
    location = await getRexLocation();
  } catch (error) {
    errors.push(`Rex rename failed: ${error instanceof Error ? error.message : String(error)}`);
    return { window, session, errors };
  }
  if (!location) return { window, session, errors };

  try {
    await execFileAsync("rex", ["window", "rename", location.windowId, name]);
    window = true;
  } catch (error) {
    errors.push(`Rex tab rename failed: ${error instanceof Error ? error.message : String(error)}`);
  }

  try {
    await execFileAsync("rex", ["session", "rename", location.sessionId, name]);
    session = true;
  } catch (error) {
    errors.push(`Rex session rename failed: ${error instanceof Error ? error.message : String(error)}`);
  }

  return { window, session, errors };
}

async function renameRexTabIfDefault(name: string): Promise<void> {
  const location = await getRexLocation();
  if (!location) return;

  const label = await getRexWindowLabel(location.windowId);
  if (isDefaultRexWindowLabel(location.windowId, label)) {
    await execFileAsync("rex", ["window", "rename", location.windowId, name]);
  }
}

function formatRenameMessage(name: string, rex: RexRenameOutcome): { message: string; level: "info" | "warning" } {
  const targets: string[] = [];
  if (rex.window) targets.push("Rex tab");
  if (rex.session) targets.push("Rex session");
  const summary = targets.length > 0 ? `Session and ${targets.join(", ")} renamed: ${name}` : `Session renamed: ${name}`;
  if (rex.errors.length > 0) return { message: `${summary}\n${rex.errors.join("\n")}`, level: "warning" };
  return { message: summary, level: "info" };
}

export default function sessionRename(pi: ExtensionAPI): void {
  let autoAttempted = false;
  let active: AbortController | null = null;

  function cancelActive(): void {
    active?.abort();
    active = null;
  }

  function begin(signal?: AbortSignal): AbortController {
    cancelActive();
    const controller = new AbortController();
    if (signal) {
      if (signal.aborted) controller.abort(signal.reason);
      else signal.addEventListener("abort", () => controller.abort(signal.reason), { once: true });
    }
    active = controller;
    return controller;
  }

  function finish(controller: AbortController): void {
    if (active === controller) active = null;
  }

  async function syncRex(name: string): Promise<RexRenameOutcome> {
    try {
      return await renameRexTargets(name);
    } catch (error) {
      return {
        window: false,
        session: false,
        errors: [`Rex rename failed: ${error instanceof Error ? error.message : String(error)}`],
      };
    }
  }

  async function renameFromConversation(
    ctx: ExtensionContext,
    controller: AbortController,
    options: { onlyIfUnnamed?: boolean } = {},
  ): Promise<RenameOutcome> {
    const context = collectRenameContext(getSessionMessages(ctx));
    if (!context) return { ok: false, error: "no conversation to rename yet" };

    try {
      const name = await generateSessionName(ctx, context, controller.signal);
      if (controller.signal.aborted || active !== controller) {
        return { ok: false, error: "rename cancelled" };
      }
      if (options.onlyIfUnnamed && pi.getSessionName()?.trim()) {
        return { ok: false, error: "session already has a name" };
      }
      pi.setSessionName(name);
      return { ok: true, name };
    } catch (error) {
      if (controller.signal.aborted) return { ok: false, error: "rename cancelled" };
      return { ok: false, error: error instanceof Error ? error.message : String(error) };
    }
  }

  pi.on("session_start", async () => {
    cancelActive();
    autoAttempted = false;

    const name = pi.getSessionName()?.trim();
    if (!name) return;
    try {
      await renameRexTabIfDefault(name);
    } catch {
      // Keep session startup quiet if Rex is unavailable or rejects the rename.
    }
  });

  pi.on("session_shutdown", () => {
    cancelActive();
    autoAttempted = false;
  });

  pi.on("agent_settled", (_event, ctx) => {
    if (autoAttempted) return;
    if (pi.getSessionName()?.trim()) return;
    if (!collectRenameContext(getSessionMessages(ctx))) return;

    autoAttempted = true;
    const controller = begin();
    void (async () => {
      try {
        const outcome = await renameFromConversation(ctx, controller, { onlyIfUnnamed: true });
        if (outcome.ok) {
          ctx.ui.notify(`Session named: ${outcome.name}`, "info");
          void syncRex(outcome.name).catch(() => {});
        }
      } finally {
        finish(controller);
      }
    })();
  });

  pi.registerCommand("rename", {
    description: "Rename the session from the conversation with the current model (or /rename <name>)",
    handler: async (args, ctx) => {
      const literal = args.trim();
      if (literal) {
        cancelActive();
        pi.setSessionName(literal);
        const rex = await syncRex(literal);
        const note = formatRenameMessage(literal, rex);
        ctx.ui.notify(note.message, note.level);
        return;
      }

      const controller = begin(ctx.signal);
      try {
        const outcome = await renameFromConversation(ctx, controller);
        if (!outcome.ok) {
          ctx.ui.notify(`Could not rename session: ${outcome.error}`, "error");
          return;
        }
        const rex = await syncRex(outcome.name);
        const note = formatRenameMessage(outcome.name, rex);
        ctx.ui.notify(note.message, note.level);
      } finally {
        finish(controller);
      }
    },
  });

  pi.registerTool({
    name: "rename_session",
    label: "Rename Session",
    description:
      "Rename the current Pi session using the active model and the latest conversation focus. Use when the conversation shifts to a different task and the session name is stale.",
    promptSnippet: "Rename the current session from the conversation's current focus",
    promptGuidelines: [
      "Use rename_session when the conversation shifts to a substantially different topic and the session name no longer describes it.",
    ],
    parameters: { type: "object", properties: {}, additionalProperties: false },
    executionMode: "sequential",
    async execute(_toolCallId, _params, signal, _onUpdate, ctx) {
      const controller = begin(signal);
      try {
        const outcome = await renameFromConversation(ctx, controller);
        if (!outcome.ok) {
          return {
            content: [{ type: "text", text: `Could not rename session: ${outcome.error}` }],
            details: { name: null },
            isError: true,
          };
        }
        const rex = await syncRex(outcome.name);
        return {
          content: [{ type: "text", text: `Session renamed to "${outcome.name}".` }],
          details: { name: outcome.name, rex },
        };
      } finally {
        finish(controller);
      }
    },
  });
}
