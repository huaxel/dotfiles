/** Shared shape and value helpers for provider responses. */
export type JsonObject = Record<string, unknown>;
export declare function asObject(value: unknown): JsonObject | undefined;
/** A finite number already typed as a number. */
export declare function finiteNumber(value: unknown): number | undefined;
/** A finite number given as a number or a non-empty numeric string. */
export declare function numericValue(value: unknown): number | undefined;
/** Parse a non-empty string into a valid Date. */
export declare function parseDateString(value: unknown): Date | undefined;
