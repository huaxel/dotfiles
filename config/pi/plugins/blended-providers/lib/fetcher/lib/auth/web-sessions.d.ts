export declare const DEFAULT_QUOTA_SESSIONS_FILE = "quota-sessions.json";
type JsonObject = Record<string, unknown>;
export declare function loadQuotaSessions(): JsonObject;
/** Cookie header for a provider id in quota-sessions.json (string or { cookie }). */
export declare function quotaSessionCookie(providerId: string): string | undefined;
export {};
