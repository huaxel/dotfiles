import type { QuotaFetchOptions, QuotaSnapshot, QuotaWindow } from "../shared/quota-types.ts";
export { readVibeEnvFileApiKey, readVibeKeyringApiKey } from "./vibe-secrets.ts";
export declare const MISTRAL_API_ORIGIN = "https://api.mistral.ai";
export declare const MISTRAL_BUDGET_PATH = "/v1/billing/budget";
export declare const MISTRAL_ADMIN_ORIGIN = "https://admin.mistral.ai";
export declare const MISTRAL_SUBSCRIPTION_PAGE_PATH = "/subscription";
export interface MistralBudget {
    usagePercentage: number;
    initialBudget: number;
    currency: string;
    resetAt?: Date;
}
export interface MistralBudgets {
    api?: MistralBudget;
    vibe?: MistralBudget;
}
/**
 * `/v1/billing/budget` reports the monthly allowances: `api_budget` for the
 * API allowance and `vibe_budget` for Vibe Code. The same object is repeated
 * at the root for the API allowance, which is the fallback when a response
 * omits the nested key.
 */
export declare function parseMistralBudgets(data: unknown): MistralBudgets;
/**
 * The admin subscription page embeds the same budgets as React Server
 * Component flight data, so the session-cookie path parses the page instead of
 * calling a JSON endpoint.
 *
 * A page with no flight data at all is not the subscription page (a Cloudflare
 * challenge or an error page also answers 200), so it fails rather than
 * reporting that the account has no allowance.
 */
export declare function parseMistralBudgetPage(html: string): MistralBudgets;
/** One window per allowance Mistral reports: the API allowance and Vibe Code. */
export declare function buildMistralWindows(budgets: MistralBudgets): QuotaWindow[];
/**
 * Monthly Mistral allowances.
 *
 * The API key reads `/v1/billing/budget`, which reports both the API and Vibe
 * Code allowances as percentages with their reset date. Keys are tried in
 * order (explicit, `MISTRAL_API_KEY`, `auth.json`, Vibe's `$VIBE_HOME/.env`,
 * then the Vibe CLI's OS keyring credential) so a stale pi key cannot hide
 * the account Vibe uses. A Vibe OIDC session is tried next, then the admin
 * subscription page with the browser session cookie from
 * `quota-sessions.json` (`mistral.cookie`). No allowance means no percentage:
 * an account whose plan exposes neither reports `allowance-not-exposed`
 * rather than a fake 0%.
 */
export declare function fetchMistralUsage(options?: QuotaFetchOptions): Promise<QuotaSnapshot>;
