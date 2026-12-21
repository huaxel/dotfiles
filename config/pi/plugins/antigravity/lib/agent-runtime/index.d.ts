import { type ChildProcess } from "node:child_process";
import type { Readable } from "node:stream";
export { FrameTooLargeError, readFrames, type ReadFramesOptions } from "./read-frames.js";
export interface AgentStdioOptions {
    stderrTailBytes?: number;
    /** Optional UTF-8 stderr observer. The callback must not throw. */
    onStderr?: (chunk: string) => void;
}
export interface AgentProcessOptions extends AgentStdioOptions {
    cwd: string;
    env: NodeJS.ProcessEnv;
    /** Only for a native command-line host whose arguments are already escaped. */
    windowsVerbatimArguments?: boolean;
    /** Gates launch only; callers decide whether an in-flight turn can be cancelled in-band. */
    signal?: AbortSignal;
}
export interface StopOptions {
    /** Allow a cooperative process to exit on EOF, then try SIGTERM on POSIX. */
    graceful?: boolean;
    /** Budget for each cooperative phase; a forced stop skips both. */
    graceMs?: number;
    /**
     * Budget for the forced transition, measured from the first call that forces
     * it. A later forced call joins that transition instead of extending it.
     */
    killWaitMs?: number;
}
export type Exit = {
    code: number | null;
    signal: NodeJS.Signals | null;
    error?: Error;
};
export interface AgentStdio {
    stderrTail(): string;
    /** Writes one JSON line; the protocol/shape and turn cancellation belong to the caller. */
    write(frame: unknown, options?: {
        signal?: AbortSignal;
    }): Promise<void>;
}
export interface AgentProcess extends AgentStdio {
    readonly stdout: Readable;
    /** Settles once the subprocess has exited and its stdio has closed. */
    readonly closed: Promise<Exit>;
    /** Whether the child is still accepting frames. A write can still race process exit. */
    readonly writable: boolean;
    readonly exitCode: number | null;
    /**
     * Stop once. A later immediate stop escalates an in-progress graceful
     * shutdown: it wakes that caller's wait and both observe the same settlement.
     * The first forced call decides the kill budget; later calls join it.
     */
    stop(options?: StopOptions): Promise<Exit>;
}
/**
 * Attach once to a spawned child when the adapter owns its launch and teardown.
 *
 * `stderr` must stay an unencoded byte stream for the lifetime of the
 * attachment: attach before calling `setEncoding()`, and do not use object
 * mode or string writes. A stream that already reports an encoding or object
 * mode throws a `TypeError` here, before any listener is installed, instead
 * of failing later inside the `data` handler where the caller cannot catch it.
 * The check runs once, so a caller that changes the stream afterwards is not
 * detected.
 */
export declare function attachAgentStdio({ stdin, stderr }: Pick<ChildProcess, "stdin" | "stderr">, options?: AgentStdioOptions): AgentStdio;
/** Spawn an executable directly; vendor/path resolution and Windows shim escaping are caller policy. */
export declare function startAgentProcess(command: string, args: readonly string[], options: AgentProcessOptions): AgentProcess;
