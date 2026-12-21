type JsonObject = Record<string, unknown>;
export declare function getAgentDir(): string;
export declare function loadAuthJson(): JsonObject;
/**
 * Extract a provider block from auth.json as a plain object, when present.
 * The raw auth entry narrows to `object` after a typeof check, which has no
 * index signature, so this casts once to keep callers typed.
 */
export declare function authProviderBlock(auth: JsonObject, key: string): JsonObject | undefined;
export declare function resolveAuthValue(value: unknown): string | undefined;
export declare function authCredential(...keys: string[]): string | undefined;
export {};
