import type { QuotaFetchOptions } from "../shared/quota-types.ts";
export interface VibeOidcConfig {
    issuer: string;
    clientId: string;
    audience: string;
}
interface VibeOidcTenant {
    selection: string;
    organizationId: string;
    workspaceId: string;
}
export interface VibeOidcTokens {
    issuer: string;
    clientId: string;
    audience: string;
    subject: string;
    accessToken: string;
    refreshToken?: string;
    idToken: string;
    expiresAt: number;
    idTokenExpiresAt?: number;
    tenant?: VibeOidcTenant;
}
export declare function resolveVibeOidcConfig(env?: NodeJS.ProcessEnv): VibeOidcConfig | undefined;
export declare function parseVibeOidcTokens(text: string): VibeOidcTokens | undefined;
/**
 * Authorization headers for Vibe's OIDC sign-in, when that is the active mode.
 *
 * Reads the stored OIDC bundle Vibe keeps in its OS keyring or
 * `$VIBE_HOME/oidc_tokens.json`. A fresh ID token is used as-is; an expired one
 * is refreshed through Vibe's own resolver so token rotation, locking and
 * validation stay in the CLI that owns the credential. The headers are only
 * ever sent to the Mistral API.
 */
export declare function resolveVibeOidcHeaders(options?: QuotaFetchOptions): Promise<Record<string, string> | undefined>;
export {};
