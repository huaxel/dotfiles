import { useEffect, useEffectEvent, useState } from "react";
import { Meter } from "@earendil-works/elanor-react";
import { ConversationChoice } from "@earendil-works/pi-roam/v1/sessions";
import { homePath, useAction, useHeld, useLinkHref, useMessages } from "@earendil-works/pi-roam/v1/web";
import { useSessionModels } from "@earendil-works/pi-roam/v1/web/providers";
import type { ComposerButtonProps } from "@earendil-works/pi-roam/v1/web/transcript";
import { type UsageProviderRow, UsageApp, UsageObject } from "./contract.ts";
import { messages } from "./messages.ts";
import styles from "./usage.module.css";

const READ = ["snapshots"] as const;
const CHOICE = ["model"] as const;

function norm(value: string): string {
	return value.toLowerCase().replace(/[^a-z0-9]+/g, "");
}

function matchUsageRow(
	rows: readonly UsageProviderRow[],
	providerId: string,
	name: string | undefined,
	providerName: string | undefined,
): UsageProviderRow | undefined {
	const names = [name, providerName].filter((value): value is string => typeof value === "string" && value.length > 0);
	const normalized = names.map(norm);
	const direct = rows.find((row) => normalized.includes(norm(row.label)) || normalized.includes(norm(row.provider)) || row.provider === providerId);
	if (direct) return direct;
	const has = (part: string) => normalized.some((value) => value.includes(part));
	const alias = has("opencode")
		? "opencode-go"
		: has("vercel")
			? "vercel-ai-gateway"
			: has("opendesign") || has("open-design")
				? "opendesign"
				: has("vibe")
					? "vibe"
					: has("mistral")
						? "mistral"
						: has("codex")
							? "codex"
							: has("claude") || has("anthropic")
								? "claude"
								: has("copilot")
									? "copilot"
									: has("gemini") || has("google-gemini")
										? "gemini"
										: has("zai") || has("z.ai") || has("glm")
											? "zai"
											: has("grok")
												? "grok"
												: has("cursor")
													? "cursor"
													: has("kimi")
														? "kimi"
														: has("cline")
															? "cline-pass"
															: undefined;
	return alias === undefined ? undefined : rows.find((row) => row.provider === alias);
}

function semanticFor(used: number): "neutral" | "warning" | "negative" {
	return used >= 95 ? "negative" : used >= 80 ? "warning" : "neutral";
}

export function UsageFooterPart({ where }: ComposerButtonProps) {
	const { t } = useMessages(messages);
	const href = useLinkHref();
	const session = where.session;
	const conversation = where.conversation;
	const choiceHold = useHeld(
		ConversationChoice,
		session !== undefined && conversation !== undefined ? { session, conversation } : undefined,
		CHOICE,
	);
	const offered = useSessionModels(session, "own");
	const usageHold = useHeld(UsageObject, session !== undefined ? {} : undefined, READ);
	const heldUsage = usageHold.kind === "ready" ? usageHold.held : undefined;
	const action = useAction(heldUsage);
	const [rows, setRows] = useState<readonly UsageProviderRow[] | undefined>(undefined);
	const load = useEffectEvent(async () => {
		if (heldUsage === undefined) return;
		const result = await action.run((ctx) => heldUsage.plain.snapshot({ refresh: false }, ctx));
		if (result.kind === "done") setRows(result.value);
	});
	const modelChoice = choiceHold.kind === "ready" ? choiceHold.held.data.model : null;
	const providerId = modelChoice?.provider;
	const providerRow = providerId !== undefined && offered.kind === "ready"
		? offered.rows.find((row) => row.provider === providerId)
		: undefined;
	const providerName = providerRow?.name ?? providerRow?.providerName;
	useEffect(() => {
		if (session !== undefined && heldUsage !== undefined && providerId !== undefined && rows === undefined) void load();
	}, [session, heldUsage, providerId, rows]);
	if (session === undefined || conversation === undefined || providerId === undefined) return null;
	if (rows === undefined) return null;
	const row = matchUsageRow(rows, providerId, providerRow?.name, providerRow?.providerName);
	if (row === undefined) return null;
	if (row.windows.length === 0 && !row.error) return null;
	const detail = row.windows
		.map((window) => {
			const reset = window.resetDescription
				?? (window.resetsIn ? t("resetsIn", window.resetsIn) : typeof window.resetsAt === "string" ? t("resetsAt", String(window.resetsAt)) : undefined);
			return `${window.label}: ${t("used", window.usedPercent)}${reset ? ` · ${reset}` : ""}`;
		})
		.join("\n") || row.error || "";
	return (
		<a data-usage-footer={row.provider} href={href(homePath([], UsageApp))} title={`${row.label} — ${detail}`} className={styles.footer}>
			<span className={styles.footerProvider}>{row.label}</span>
			{row.windows.length === 0 ? (
				<span className={styles.footerWindow}>{t("providerError")}</span>
			) : (
				row.windows.map((window) => {
					const used = Math.max(0, Math.min(100, window.usedPercent));
					const reset = window.resetDescription
						?? (window.resetsIn ? t("resetsIn", window.resetsIn) : typeof window.resetsAt === "string" ? t("resetsAt", String(window.resetsAt)) : undefined);
					return (
						<span
							key={`${window.label}-${window.resetsAt ?? window.resetsIn ?? ""}`}
							className={styles.footerWindow}
							title={`${row.label} — ${window.label}: ${t("used", used)}${reset ? ` · ${reset}` : ""}`}
						>
							<span>{window.label}</span>
							<Meter.Root aria-hidden max={100} semantic={semanticFor(used)} value={used}>
								<Meter.Track className={styles.compactMeter}>
									<Meter.Indicator />
								</Meter.Track>
							</Meter.Root>
							<span>{Math.round(used)}%</span>
						</span>
					);
				})
			)}
		</a>
	);
}
