export declare const VIBE_API_KEY_NAME = "MISTRAL_API_KEY";
export declare function vibeHomePath(): string;
/**
 * A secret Vibe stored in the OS keyring: the macOS Keychain on macOS and
 * Secret Service (through `secret-tool`) on Linux. The value only goes into an
 * Authorization header or a token parser, never into a snapshot or an error.
 * The platform parameter is for tests.
 */
export declare function readVibeKeyringSecret(service: string, account: string, platform?: NodeJS.Platform): Promise<string | undefined>;
/**
 * The Mistral API key the Vibe CLI keeps in the OS keyring.
 *
 * Vibe stores the key it signs in with under the `ai.mistral.vibe` service
 * (older installs used `vibe`), username `MISTRAL_API_KEY`. Reading the CLI's
 * own credential lets the `vibe` provider's usage row follow the account Vibe
 * actually bills when pi's `auth.json` holds an older key.
 */
export declare function readVibeKeyringApiKey(platform?: NodeJS.Platform): Promise<string | undefined>;
/**
 * The plaintext fallback Vibe writes to `$VIBE_HOME/.env` (default
 * `~/.vibe/.env`) when no OS keyring backend is available, as on headless
 * Linux, containers and SSH sessions. The file is owner-only; unreadable,
 * oversized or FIFO paths are ignored.
 */
export declare function readVibeEnvFileApiKey(): string | undefined;
