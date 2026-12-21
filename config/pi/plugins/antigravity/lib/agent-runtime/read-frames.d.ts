import { type Readable } from "node:stream";
export interface ReadFramesOptions {
    /** Maximum raw bytes before LF (including CR for CRLF). */
    maxFrameBytes: number;
    signal?: AbortSignal;
}
export declare class FrameTooLargeError extends RangeError {
    readonly maxFrameBytes: number;
    constructor(maxFrameBytes: number);
}
/**
 * Read UTF-8 lines without LF or its preceding CR. Empty lines and a nonempty
 * final line without LF are yielded. JSON parsing belongs to the caller.
 *
 * Use an unencoded byte stream with no other readers. Once reading starts,
 * abort, early return, or framing failure destroys the input stream, not the
 * subprocess. The caller still owns worker teardown.
 */
export declare function readFrames(source: Readable, { maxFrameBytes, signal }: ReadFramesOptions): AsyncGenerator<string, void, void>;
