import type { AgentMessage } from "@earendil-works/pi-agent-core";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Buffer } from "node:buffer";

/**
 * Ephemeral context projection for Pi.
 *
 * Long agent sessions are ~99% machine scaffolding: provider reasoning replay,
 * tool-call payloads, and tool output. Dialogue is under 1%. Compaction is the
 * only existing lever, and it is a *persistent* mutation of the session log that
 * fires all-or-nothing at a token threshold.
 *
 * This extension adds the missing middle layer: a per-request projection of the
 * outgoing message list that degrades old scaffolding in place, never touches
 * user text or assistant decisions, and leaves session data untouched. Because
 * degradation is monotone (a message crosses each horizon once and stays
 * degraded), the prompt prefix changes only at horizon crossings, not on every
 * request.
 *
 * Modes: `report` (default: measures every request and changes none) and
 * `apply`. The projection itself (`projectMessages`) is pure and tested.
 *
 * Known interactions:
 * - The hook has no way to identify a summarization call, so in `apply` mode an
 *   LLM-based compaction sees the projected view and may write a thinner
 *   summary. pi-vcc (deterministic extraction from the session) is unaffected.
 * - The cut only moves once per `batchMessages`, so the prompt prefix is stable
 *   between batches and the provider cache survives; the cost is one re-read per
 *   batch instead of one per request.
 * - `/ctxproj off` or `PI_CTX_PROJECTION=off` disables it for a session or shell.
 */

export type ProjectionMode = "off" | "report" | "apply";

/** Only the part of pi's command context this extension uses. */
type CommandCtx = { ui: { notify(message: string, type: "info" | "error"): void } };

export interface ProjectionPolicy {
  mode: ProjectionMode;
  /**
   * Messages, counted from the end, left completely untouched.
   *
   * Horizons are measured in messages, not turns: a single agentic turn can run
   * for hundreds of messages, so turn-based horizons degrade nothing at all in
   * exactly the sessions that need this most.
   */
  preserveMessages: number;
  /**
   * Grain of the horizon, in messages from the end.
   *
   * The cut is rounded down to a multiple of this, so consecutive requests reuse
   * the same horizon and the prompt prefix stays byte-identical until the cut
   * moves by a whole batch. This is the cache-stability knob: the projection
   * changes at most once every `batchMessages` requests.
   */
  batchMessages: number;
  /** Extra messages beyond the cut that must age before arguments are truncated. */
  argsExtraMessages: number;
  /** Longest string kept inside a tool-call argument. */
  argsMaxStringChars: number;
  /** Head/tail characters kept when a tool result is elided. */
  resultHeadChars: number;
  resultTailChars: number;
  /** Tool names whose arguments are never truncated (they record edits). */
  preserveArgTools: string[];
  /** Tool names whose results are never elided. */
  preserveResultTools: string[];
  /** Replace stale tool-result screenshots with a text placeholder. */
  elideResultImages: boolean;
  /**
   * Whether reasoning blocks may be removed. `auto` decides per wire protocol.
   *
   * The evidence is not symmetric with tool output: dropping earlier reasoning
   * lost 9-23pp of fully correct answers on HotpotQA across four models
   * (arXiv 2611.10982) and costs 1.7-1.9x more when the server reuses generated
   * state. On Claude models with preserved thinking, a client-side edit to an
   * earlier turn can invalidate the thinking blocks of every later turn (400, or
   * a silent server-side drop). On Gemini, thought signatures are required for
   * function calling. So `auto` removes reasoning only where the wire protocol
   * treats it as optional replay data.
   */
  reasoning: "auto" | "off" | "drop";
  /**
   * Stop eliding a (tool, target) pair once the agent re-calls it: a re-fetch is
   * how the agent pays for a mask it needed, and repeating one is a signal to
   * leave that target alone.
   */
  refetchBackoff: boolean;
  /**
   * Require an economic reason to move the horizon, not just elapsed messages.
   *
   * Every horizon move rewrites the prompt prefix, and cache reads are ~10x
   * cheaper than cache writes. Removing old observations saved 19-36% at flat
   * pricing and *cost* 38-116% more with a 10x cache discount (arXiv 2611.22238);
   * with 9,400 runs, 0 of 42 masking configurations was cheaper cache-aware
   * (arXiv 2610.35496). So the cut advances only when the reads saved on the
   * stale tail over the remaining horizon exceed one rewrite of the prefix.
   */
  gate: boolean;
  /**
   * Window pressure overrides the gate: above this % of the window, trimming
   * happens regardless of economics, because the alternative is compaction.
   */
  pressureBypassPercent: number;
  economics: { horizonTurns: number; cacheReadRatio: number; cacheWriteRatio: number };
  /** Cap on the share of the request one projection step may remove. */
  maxSavingsFraction: number;
  /** Skip projection entirely below this many messages. */
  minMessages: number;
  /** Add one stable notice explaining elisions. */
  notice: boolean;
}

export const DEFAULT_POLICY: ProjectionPolicy = {
  mode: "report",
  preserveMessages: 24,
  batchMessages: 24,
  argsExtraMessages: 12,
  argsMaxStringChars: 400,
  resultHeadChars: 600,
  resultTailChars: 200,
  preserveArgTools: ["edit", "write", "patch", "apply_patch"],
  preserveResultTools: ["edit", "write", "patch", "ask_user", "memory_write"],
  elideResultImages: true,
  reasoning: "auto",
  refetchBackoff: true,
  gate: true,
  pressureBypassPercent: 65,
  economics: { horizonTurns: 30, cacheReadRatio: 0.1, cacheWriteRatio: 1.25 },
  maxSavingsFraction: 0.35,
  minMessages: 8,
  notice: true,
};

/** Marker shared by every elision. Its presence makes projection idempotent. */
export const ELISION_MARKER = "[context projection]";

/**
 * The standing notice. Regenerated only when the horizon moves (the counts change
 * then), so the prompt prefix stays byte-identical between batches.
 *
 * Evidence for spelling out what was removed rather than quietly shrinking it:
 * transparent-compact (arXiv 2610.20116) beat pi-vcc on commitment probes (75.6%
 * vs 54.8%) and cut confident-but-wrong failures from 33-56% to 15-37% purely by
 * declaring removals and keeping prose verbatim. Anthropic (arXiv 2610.31778)
 * finds compaction drops "how the agent should work" instructions ~6x more often
 * than specs, which is the failure this line exists to prevent.
 */
export function projectionNotice(report: ProjectionReport): string {
  const parts: string[] = [];
  if (report.resultsElided > 0) parts.push(`${report.resultsElided} tool result(s)`);
  if (report.reasoningDropped > 0) parts.push(`${report.reasoningDropped} reasoning block(s)`);
  if (report.argsTruncated > 0) parts.push(`${report.argsTruncated} tool call argument(s)`);
  if (report.imagesElided > 0) parts.push(`${report.imagesElided} screenshot(s)`);
  return (
    `${ELISION_MARKER} ${parts.join(", ") || "nothing"} removed from earlier turns. ` +
    "The text here is a record of what was said, not verification of its claims: re-run the tool " +
    "(its call and arguments are visible) before relying on anything that is no longer shown, " +
    "re-read a file before editing it, and check the repository for state you can only infer. " +
    "Everything removed is still in the session log."
  );
}

// ── estimation ────────────────────────────────────────────────────────────

/** Text token estimate used throughout this analysis: chars/4. */
export function estimateTokens(value: unknown): number {
  return Math.ceil(estimateChars(value) / 4);
}

function estimateChars(value: unknown): number {
  if (typeof value === "string") return value.length;
  if (Array.isArray(value)) return value.reduce((sum, item) => sum + estimateChars(item), 0);
  if (value && typeof value === "object") {
    let sum = 0;
    for (const key of Object.keys(value as Record<string, unknown>)) {
      sum += key.length + estimateChars((value as Record<string, unknown>)[key]);
    }
    return sum;
  }
  if (value === null || value === undefined) return 0;
  return String(value).length;
}

/**
 * Screenshots are billed by pixel geometry, not by base64 length, so length/4 is
 * off by two orders of magnitude. Read the dimensions from the header instead.
 * `w*h/750` is Anthropic's resized-pixel approximation and a fair common
 * denominator; unreadable headers fall back to a mid-size image.
 */
export function imageTokens(base64: string): number {
  let width = 0;
  let height = 0;
  try {
    const head = Buffer.from(base64.slice(0, 8192), "base64");
    if (head.length >= 24 && head[0] === 0x89 && head[1] === 0x50) {
      width = head.readUInt32BE(16);
      height = head.readUInt32BE(20);
    } else if (head.length > 4 && head[0] === 0xff && head[1] === 0xd8) {
      let offset = 2;
      while (offset + 9 < head.length) {
        if (head[offset] !== 0xff) {
          offset += 1;
          continue;
        }
        const marker = head[offset + 1];
        const length = head.readUInt16BE(offset + 2);
        const isFrameHeader =
          marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
        if (isFrameHeader) {
          height = head.readUInt16BE(offset + 5);
          width = head.readUInt16BE(offset + 7);
          break;
        }
        offset += 2 + length;
      }
    }
  } catch {
    return DEFAULT_IMAGE_TOKENS;
  }
  if (width <= 0 || height <= 0) return DEFAULT_IMAGE_TOKENS;
  return Math.ceil((width * height) / 750);
}

const DEFAULT_IMAGE_TOKENS = 1500;

// ── structure ─────────────────────────────────────────────────────────────

type AnyMessage = Record<string, unknown> & { role?: string; content?: unknown };

export function blocksOf(message: AnyMessage): Record<string, unknown>[] {
  return Array.isArray(message.content) ? (message.content as Record<string, unknown>[]) : [];
}

function isUserBoundary(message: AnyMessage): boolean {
  const role = message.role;
  return role === "user" || role === "compactionSummary" || role === "branchSummary";
}

/**
 * Turn numbers per message. A turn starts at a user/summary message; tool
 * results and assistant blocks belong to the turn that produced them. Reported
 * for diagnostics only: horizons are measured in messages (see `preserveMessages`).
 */
export function turnIndexByMessage(messages: readonly AnyMessage[]): number[] {
  let turn = -1;
  return messages.map((message) => {
    if (isUserBoundary(message)) turn += 1;
    return turn < 0 ? 0 : turn;
  });
}

export function kindOf(message: AnyMessage, block: Record<string, unknown>): string {
  const type = block.type;
  if (type === "image") return "image";
  if (message.role === "toolResult") return "toolOutput";
  if (type === "thinking") return "reasoning";
  if (type === "toolCall") return "toolArgs";
  if (type === "text") return message.role === "user" ? "userText" : "assistantText";
  return "other";
}

export function blockTokens(message: AnyMessage, block: Record<string, unknown>): number {
  if (block.type === "image" && typeof block.data === "string") return imageTokens(block.data);
  if (message.role === "toolResult" && block.type !== "text") return 0;
  return estimateTokens(block);
}

export interface ProjectionStats {
  reasoningDropped: number;
  imagesElided: number;
  argsTruncated: number;
  resultsElided: number;
}

export interface ProjectionReport extends ProjectionStats {
  changed: boolean;
  messageCount: number;
  tokensBefore: number;
  tokensAfter: number;
  savedTokens: number;
  savedFraction: number;
  byKind: Record<string, { before: number; after: number }>;
  /** (tool, target) pairs this projection elided, for re-fetch backoff. */
  elidedKeys: string[];
  skipped: "off" | "too-small" | "gated" | null;
  /** Present in report/off modes: what an unlimited projection would free. */
  uncappedFreed: number;
}

/**
 * Wire protocols where earlier reasoning is optional replay data rather than
 * required state, with the reason:
 *
 * - `openai-completions`: `reasoning_content` from previous turns is not part of
 *   the conversation contract (DeepSeek's own guidance is not to send it back);
 *   local OpenAI-compatible servers ignore it.
 * - `openai-responses` / `-codex-` / `azure-`: reasoning items are optional input
 *   items; omitting an older one only drops that chain of thought.
 *
 * Everything else keeps its reasoning: `anthropic-messages` binds a thinking
 * block to the prefix that preceded it (edit an earlier turn and every later
 * signature fails the check), `google-*` requires thought signatures to carry
 * function calls, and `mistral-`/`bedrock-` have no documented rule.
 */
export const DROPPABLE_REASONING_APIS: readonly string[] = [
  "openai-completions",
  "openai-responses",
  "openai-codex-responses",
  "azure-openai-responses",
];

/** Effective reasoning rule for one request. */
export function resolveReasoningMode(
  policyReasoning: ProjectionPolicy["reasoning"],
  api: string | undefined,
): "drop" | "off" {
  if (policyReasoning === "off" || policyReasoning === "drop") return policyReasoning;
  return api !== undefined && DROPPABLE_REASONING_APIS.includes(api) ? "drop" : "off";
}

/** Identity of a tool call target, used for elision and re-fetch backoff. */
export function toolKey(name: string, args: Record<string, unknown> | undefined): string {
  if (!args) return `${name}|`;
  const target = args.path ?? args.file_path ?? args.url ?? args.command ?? args.query ?? args.pattern;
  return `${name}|${typeof target === "string" ? target.slice(0, 200) : ""}`;
}

/**
 * Nadir's batching rule, adapted: advance the cut only when the cache reads
 * saved on the stale tail over the remaining horizon beat one prefix rewrite.
 */
export function shouldAdvance(
  freedTokens: number,
  stableTokens: number,
  economics: { horizonTurns: number; cacheReadRatio: number; cacheWriteRatio: number },
): boolean {
  if (freedTokens <= 0) return false;
  const keepCost = freedTokens * economics.cacheReadRatio * economics.horizonTurns;
  const rewriteCost = stableTokens * economics.cacheWriteRatio;
  return keepCost > rewriteCost;
}

/** Oldest message index that stays untouched, quantized to whole batches. */
export function horizonCut(messageCount: number, policy: ProjectionPolicy): number {
  const boundary = messageCount - policy.preserveMessages;
  if (boundary <= 0) return 0;
  return Math.floor(boundary / policy.batchMessages) * policy.batchMessages;
}

// ── degradation ───────────────────────────────────────────────────────────

/** Truncate long strings inside an argument object without changing their type. */
export function truncateArgs(value: unknown, maxChars: number): { value: unknown; changed: boolean } {
  if (typeof value === "string") {
    if (value.length <= maxChars || value.includes(ELISION_MARKER)) return { value, changed: false };
    const elided = value.length - maxChars;
    return { value: `${value.slice(0, maxChars)}… ${ELISION_MARKER} ${elided} chars elided`, changed: true };
  }
  if (Array.isArray(value)) {
    let changed = false;
    const next = value.map((item) => {
      const result = truncateArgs(item, maxChars);
      changed ||= result.changed;
      return result.value;
    });
    return { value: changed ? next : value, changed };
  }
  if (value && typeof value === "object") {
    let changed = false;
    const next: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value as Record<string, unknown>)) {
      const result = truncateArgs(item, maxChars);
      changed ||= result.changed;
      next[key] = result.value;
    }
    return { value: changed ? next : value, changed };
  }
  return { value, changed: false };
}

/** Human-readable target of a tool call, for the restore hint. */
export function describeTarget(callArgs: Record<string, unknown> | undefined): string {
  if (!callArgs) return "";
  const path = callArgs.path ?? callArgs.file_path ?? callArgs.url;
  if (typeof path === "string") return ` ${path}`;
  const command = callArgs.command ?? callArgs.query ?? callArgs.pattern;
  if (typeof command === "string") return ` \`${command.slice(0, 120)}${command.length > 120 ? "…" : ""}\``;
  return "";
}

export function elideResult(
  text: string,
  toolName: string,
  callArgs: Record<string, unknown> | undefined,
  policy: ProjectionPolicy,
): string | null {
  const head = Math.max(0, policy.resultHeadChars);
  const tail = Math.max(0, policy.resultTailChars);
  if (text.length <= head + tail || text.includes(ELISION_MARKER)) return null;
  const lines = text.split("\n").length;
  const restored = `re-run \`${toolName}${describeTarget(callArgs)}\` to read it again`;
  return [
    text.slice(0, head),
    `${ELISION_MARKER} ${lines} lines / ${text.length} chars elided mid-result; ${restored}.`,
    tail > 0 ? text.slice(-tail) : "",
  ]
    .filter((part) => part.length > 0)
    .join("\n");
}

export interface ProjectedContext {
  messages: AnyMessage[];
  report: ProjectionReport;
}

/** Pure projection: new objects only where something changed; input untouched. */
export function projectMessages(
  input: readonly AnyMessage[],
  policy: ProjectionPolicy = DEFAULT_POLICY,
  disabled: ReadonlySet<string> = new Set(),
): ProjectedContext {
  const byKind: Record<string, { before: number; after: number }> = {};
  let total = 0;
  for (const message of input) {
    const blocks = blocksOf(message);
    if (blocks.length === 0) {
      const tokens = estimateTokens(message.content);
      byKind.other = byKind.other ?? { before: 0, after: 0 };
      byKind.other.before += tokens;
      byKind.other.after += tokens;
      total += tokens;
      continue;
    }
    for (const block of blocks) {
      const kind = kindOf(message, block);
      const tokens = blockTokens(message, block);
      byKind[kind] = byKind[kind] ?? { before: 0, after: 0 };
      byKind[kind].before += tokens;
      byKind[kind].after += tokens;
      total += tokens;
    }
  }

  const report: ProjectionReport = {
    reasoningDropped: 0,
    imagesElided: 0,
    argsTruncated: 0,
    resultsElided: 0,
    changed: false,
    messageCount: input.length,
    tokensBefore: total,
    tokensAfter: total,
    savedTokens: 0,
    savedFraction: 0,
    byKind,
    elidedKeys: [],
    skipped: null,
    uncappedFreed: 0,
  };
  if (policy.mode === "off") {
    report.skipped = "off";
    return { messages: input as AnyMessage[], report };
  }
  if (input.length < policy.minMessages) {
    report.skipped = "too-small";
    return { messages: input as AnyMessage[], report };
  }

  // Coarse, monotone horizon: everything older than `cut` may be degraded. The
  // cut only moves when the message count crosses a whole batch, so a long
  // session rewrites its prefix once per batch instead of once per request.
  const cut = horizonCut(input.length, policy);
  if (cut <= 0) return { messages: input as AnyMessage[], report };

  // toolCallId -> arguments, so elided content can name its restoring call.
  const callArgs = new Map<string, Record<string, unknown>>();
  for (const message of input) {
    for (const block of blocksOf(message)) {
      if (block.type === "toolCall" && typeof block.id === "string") {
        callArgs.set(block.id, (block.arguments ?? {}) as Record<string, unknown>);
      }
    }
  }

  const dry = degrade(input, policy, cut, callArgs, Number.POSITIVE_INFINITY, disabled);
  report.uncappedFreed = dry.freed;
  const stable = Math.max(0, total - dry.freed);
  const gated = policy.gate && !shouldAdvance(dry.freed, stable, policy.economics);
  if (gated) {
    report.skipped = "gated";
    return { messages: input as AnyMessage[], report };
  }

  const applied =
    dry.freed <= policy.maxSavingsFraction * total
      ? dry
      : degrade(input, policy, cut, callArgs, policy.maxSavingsFraction * total, disabled);

  Object.assign(report, applied.stats);
  report.elidedKeys = applied.elidedKeys;
  report.changed = applied.changed;
  report.tokensAfter = total - applied.freed;
  report.savedTokens = report.tokensBefore - report.tokensAfter;
  report.savedFraction = total > 0 ? applied.freed / total : 0;
  for (const [kind, freed] of Object.entries(applied.freedByKind)) {
    byKind[kind] = byKind[kind] ?? { before: 0, after: 0 };
    byKind[kind].after -= freed;
  }
  // Report mode measures the same projection but hands back the original list:
  // the measurement is the product, the transform is not applied.
  return { messages: policy.mode === "report" ? (input as AnyMessage[]) : applied.messages, report };
}

interface DegradeResult {
  messages: AnyMessage[];
  changed: boolean;
  freed: number;
  freedByKind: Record<string, number>;
  stats: ProjectionStats;
  elidedKeys: string[];
}

/** The degradation pass. Pure: reads `input`, never mutates it. */
function degrade(
  input: readonly AnyMessage[],
  policy: ProjectionPolicy,
  cut: number,
  callArgs: Map<string, Record<string, unknown>>,
  budget: number,
  disabled: ReadonlySet<string>,
): DegradeResult {
  const stats: ProjectionStats = { reasoningDropped: 0, imagesElided: 0, argsTruncated: 0, resultsElided: 0 };
  const freedByKind: Record<string, number> = {};
  const elidedKeys: string[] = [];
  const out: AnyMessage[] = [];
  let freed = 0;
  let changed = false;

  const charge = (kind: string, before: number, after: number): number => {
    const gain = before - after;
    if (gain <= 0) return 0;
    if (freed + gain > budget) return 0;
    freed += gain;
    freedByKind[kind] = (freedByKind[kind] ?? 0) + gain;
    return gain;
  };

  const total = input.length;
  for (let index = 0; index < input.length; index += 1) {
    const message = input[index];
    if (index >= cut) {
      out.push(message);
      continue;
    }
    const age = total - 1 - index;
    const blocks = blocksOf(message);
    if (blocks.length === 0) {
      out.push(message);
      continue;
    }

    let messageChanged = false;
    const nextBlocks: Record<string, unknown>[] = [];

    for (const block of blocks) {
      const kind = kindOf(message, block);

      // Reasoning is removed whole, never signature-stripped: providers reject a
      // thinking block whose signature was altered. Off by default (see policy).
      if (kind === "reasoning" && policy.reasoning === "drop") {
        if (charge("reasoning", blockTokens(message, block), 0) > 0) {
          stats.reasoningDropped += 1;
          messageChanged = true;
          continue;
        }
      }

      // Arguments record what was run, so they age out later than observations.
      if (kind === "toolArgs" && age >= policy.preserveMessages + policy.argsExtraMessages) {
        const name = typeof block.name === "string" ? block.name : "";
        const args = (block.arguments ?? {}) as Record<string, unknown>;
        const skip = policy.preserveArgTools.includes(name) || disabled.has(toolKey(name, args));
        if (!skip) {
          const before = blockTokens(message, block);
          const truncated = truncateArgs(args, policy.argsMaxStringChars);
          if (truncated.changed) {
            const candidate = { ...block, arguments: truncated.value };
            if (charge("toolArgs", before, estimateTokens(candidate)) > 0) {
              stats.argsTruncated += 1;
              messageChanged = true;
              nextBlocks.push(candidate);
              continue;
            }
          }
        }
      }

      if (kind === "toolOutput") {
        const name = typeof message.toolName === "string" ? message.toolName : "";
        const key = toolKey(name, callArgs.get(message.toolCallId as string));
        const text = typeof block.text === "string" ? block.text : null;
        const skip = policy.preserveResultTools.includes(name) || (policy.refetchBackoff && disabled.has(key));
        if (text !== null && !skip) {
          const elided = elideResult(text, name, callArgs.get(message.toolCallId as string), policy);
          if (elided !== null) {
            const before = blockTokens(message, block);
            const candidate = { ...block, text: elided };
            if (charge("toolOutput", before, estimateTokens(candidate)) > 0) {
              stats.resultsElided += 1;
              elidedKeys.push(key);
              messageChanged = true;
              nextBlocks.push(candidate);
              continue;
            }
          }
        }
      }

      // Stale screenshots inside tool results are re-readable with `read`.
      // Images attached by the user are left alone by policy.
      if (kind === "image" && policy.elideResultImages && message.role === "toolResult") {
        const before = blockTokens(message, block);
        const mime = typeof block.mimeType === "string" ? block.mimeType : "image";
        const candidate = {
          type: "text",
          text: `${ELISION_MARKER} screenshot elided (${mime}, ~${before} tokens); re-run the tool that produced it to view it again.`,
        };
        if (charge("image", before, estimateTokens(candidate)) > 0) {
          stats.imagesElided += 1;
          messageChanged = true;
          nextBlocks.push(candidate);
          continue;
        }
      }

      nextBlocks.push(block);
    }

    if (messageChanged) changed = true;
    out.push(messageChanged ? { ...message, content: nextBlocks } : message);
  }

  return { messages: out, changed, freed, freedByKind, stats, elidedKeys };
}

// ── wiring ────────────────────────────────────────────────────────────────

/**
 * Resolved per call, not at import: the environment can change between a
 * session's start and its first request (and tests set it after loading).
 */
export function logPath(): string {
  const dir =
    process.env.PI_CTX_PROJECTION_STATE ??
    `${process.env.XDG_STATE_HOME ?? `${process.env.HOME ?? ""}/.local/state`}/pi-context-projection`;
  return `${dir}/context-projection.log`;
}

/** Rotate instead of growing forever: the log is advisory, not an archive. */
export const LOG_MAX_BYTES = 5 * 1024 * 1024;

function modeFromEnv(): ProjectionMode {
  const raw = (process.env.PI_CTX_PROJECTION ?? "").trim().toLowerCase();
  return raw === "apply" || raw === "report" || raw === "off" ? raw : "report";
}

/** Log cadence: one line per half minute unless the saving moved noticeably. */
export const LOG_INTERVAL_MS = 30_000;
export const LOG_DELTA = 0.02;

export function shouldLog(
  previous: { at: number; savedFraction: number } | null,
  next: { savedFraction: number },
  now: number,
): boolean {
  if (previous === null) return true;
  if (now - previous.at >= LOG_INTERVAL_MS) return true;
  return Math.abs(next.savedFraction - previous.savedFraction) >= LOG_DELTA;
}

export default function (pi: ExtensionAPI) {
  let mode: ProjectionMode = modeFromEnv();
  let lastReport: ProjectionReport | null = null;
  let lastLogged: { at: number; savedFraction: number } | null = null;
  /** Per-session elision memory, keyed by session id, for re-fetch backoff. */
  const sessions = new Map<string, { elided: Set<string>; disabled: Set<string> }>();

  pi.on("context", (event, ctx) => {
    if (mode === "off") return undefined;
    const messages = event.messages as unknown as AnyMessage[];
    const usage = typeof ctx.getContextUsage === "function" ? ctx.getContextUsage() : undefined;
    const pressured =
      typeof usage?.percent === "number" && usage.percent >= DEFAULT_POLICY.pressureBypassPercent;
    const policy: ProjectionPolicy = {
      ...DEFAULT_POLICY,
      mode,
      gate: DEFAULT_POLICY.gate && !pressured,
      reasoning: resolveReasoningMode(DEFAULT_POLICY.reasoning, ctx.model?.api),
    };
    const sessionId = ctx.sessionManager.getSessionId();
    let memory = sessions.get(sessionId);
    if (memory === undefined) {
      memory = { elided: new Set(), disabled: new Set() };
      sessions.set(sessionId, memory);
    }

    const { messages: projected, report } = projectMessages(messages, policy, memory.disabled);
    lastReport = report;
    if (report.skipped !== null) {
      const label = report.skipped === "gated" && pressured ? "pressured" : report.skipped;
      if (ctx.hasUI) ctx.ui.setStatus("ctx-projection", `ctx ${mode}: ${label}`);
      return undefined;
    }

    if (ctx.hasUI) {
      const saved = Math.round(report.savedFraction * 100);
      ctx.ui.setStatus("ctx-projection", `ctx ${mode}: -${saved}%`);
    }

    // Re-fetch backoff: a call in the untouched tail that repeats a target we
    // elided means the agent needed that content. Stop eliding that target.
    if (mode === "apply" && report.changed) {
      for (const key of report.elidedKeys) memory.elided.add(key);
      const cut = horizonCut(messages.length, policy);
      for (let index = cut; index < messages.length; index += 1) {
        for (const block of blocksOf(messages[index])) {
          if (block.type !== "toolCall") continue;
          const name = typeof block.name === "string" ? block.name : "";
          const key = toolKey(name, (block.arguments ?? {}) as Record<string, unknown>);
          if (memory.elided.has(key)) memory.disabled.add(key);
        }
      }
    }
    const now = Date.now();
    if (shouldLog(lastLogged, report, now)) {
      lastLogged = { at: now, savedFraction: report.savedFraction };
      void appendLog(report, mode);
    }

    if (mode === "report" || !report.changed) return undefined;
    const out = DEFAULT_POLICY.notice
      ? [{ role: "system", content: projectionNotice(report) }, ...projected]
      : projected;
    return { messages: out as unknown as AgentMessage[] };
  });

  pi.on("session_shutdown", () => {
    sessions.clear();
  });

  // Pi types the command handler as returning Promise<void>. The body is
  // synchronous on purpose (deno's require-await would flag an async function
  // that never awaits), so the promise is created at the boundary.
  pi.registerCommand("ctxproj", {
    description: "Context projection: /ctxproj [status|report|apply|off]",
    handler: (args: string, commandCtx: CommandCtx) => Promise.resolve(runCommand(args, commandCtx)),
  });

  function runCommand(args: string, commandCtx: CommandCtx): void {
    const arg = (args ?? "").trim().toLowerCase();
    if (arg === "report" || arg === "apply" || arg === "off") {
      mode = arg;
      commandCtx.ui.notify(`context-projection mode: ${mode}`, "info");
      return;
    }
    const report = lastReport;
    if (!report) {
      commandCtx.ui.notify(`context-projection [${mode}]: no request measured yet`, "info");
      return;
    }
    const lines = [`context-projection [${mode}] — ${report.messageCount} messages`];
    lines.push(
      `  request: ${report.tokensBefore} -> ${report.tokensAfter} tok (-${Math.round(report.savedFraction * 100)}%)`,
    );
    for (const [kind, sizes] of Object.entries(report.byKind)) {
      if (sizes.before === 0) continue;
      lines.push(`  ${kind}: ${sizes.before} -> ${sizes.after} tok`);
    }
    lines.push(
      `  actions: ${report.reasoningDropped} reasoning, ${report.imagesElided} images, ` +
        `${report.resultsElided} results, ${report.argsTruncated} args`,
    );
    lines.push(`  log: ${logPath()}`);
    commandCtx.ui.notify(lines.join("\n"), "info");
  }
}

/** Append one measurement line, rotating the file at LOG_MAX_BYTES. */
export async function appendLog(report: ProjectionReport, mode: ProjectionMode): Promise<void> {
  try {
    const { appendFile, mkdir, rename, stat } = await import("node:fs/promises");
    const { dirname } = await import("node:path");
    const target = logPath();
    await mkdir(dirname(target), { recursive: true });
    const size = await stat(target).then((info) => info.size, () => 0);
    if (size >= LOG_MAX_BYTES) await rename(target, `${target}.old`).catch(() => {});
    await appendFile(
      target,
      `${JSON.stringify({
        at: new Date().toISOString(),
        mode,
        messages: report.messageCount,
        tokensBefore: report.tokensBefore,
        tokensAfter: report.tokensAfter,
        savedFraction: Number(report.savedFraction.toFixed(4)),
        reasoningDropped: report.reasoningDropped,
        imagesElided: report.imagesElided,
        resultsElided: report.resultsElided,
        argsTruncated: report.argsTruncated,
        byKind: report.byKind,
      })}\n`,
      "utf8",
    );
  } catch {
    // Logging is advisory; never break a model request over it.
  }
}
