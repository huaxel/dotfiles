import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
/** One window as the app-server reports it, or nothing when it is absent. */
export declare function parseAppServerWindow(limit: unknown, fallbackLabel: string): QuotaWindow | undefined;
/** Parse an `account/rateLimits/read` result into a snapshot. Pure. */
export declare function parseAppServerRateLimits(input: unknown, fetchedAt?: number): QuotaSnapshot;
/** A live `codex app-server` conversation, closed by `stop()`. */
export declare class CodexAppServer {
    private child;
    private output;
    private nextId;
    private readonly pending;
    private stderr;
    private readonly binary;
    private readonly timeoutMs;
    constructor(binary: string, timeoutMs: number);
    readRateLimits(): Promise<unknown>;
    stop(): void;
    private start;
    private send;
    private handleLine;
    private fail;
    private request;
}
/**
 * Codex usage from the local CLI. Resolves to a snapshot with `error` set when
 * the CLI is missing, refuses to run, or answers with nothing usable, so a
 * caller can fall back to the HTTP source without distinguishing the cases.
 */
export declare function fetchCodexUsageFromAppServer(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
