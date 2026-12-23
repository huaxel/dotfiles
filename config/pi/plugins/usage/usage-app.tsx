import { useEffect, useEffectEvent, useState } from "react";
import { Button, Card, Heading, Meter, Stack, Text } from "@earendil-works/elanor-react";
import { ErrorLine, type AppProps, useAction, useHeld, useMessages } from "@earendil-works/pi-roam/v1/web";
import { type UsageProviderRow, type UsageWindowRow, UsageObject } from "./contract.ts";
import { messages } from "./messages.ts";
import styles from "./usage.module.css";

const READ = ["snapshots"] as const;

function semanticFor(used: number): "neutral" | "warning" | "negative" {
	return used >= 95 ? "negative" : used >= 80 ? "warning" : "neutral";
}

function resetText(window: UsageWindowRow, t: (key: "resetsIn" | "resetsAt", value: string) => string): string | undefined {
	if (window.resetDescription) return window.resetDescription;
	if (window.resetsIn) return t("resetsIn", window.resetsIn);
	if (typeof window.resetsAt === "string" && window.resetsAt) return t("resetsAt", window.resetsAt);
	if (typeof window.resetsAt === "number") return t("resetsAt", new Date(window.resetsAt).toISOString());
	return undefined;
}

function UsageWindowBar({ window, t }: { readonly window: UsageWindowRow; readonly t: (key: "resetsIn" | "resetsAt" | "used", value: string | number) => string }) {
	const used = Math.max(0, Math.min(100, window.usedPercent));
	const reset = resetText(window, t as never);
	return (
		<div className={styles.row} data-usage-window={window.label}>
			<span className={styles.windowLabel}>{window.label}</span>
			<Meter.Root aria-hidden max={100} semantic={semanticFor(used)} value={used}>
				<Meter.Track className={styles.wideMeter}>
					<Meter.Indicator />
				</Meter.Track>
			</Meter.Root>
			<span className={styles.windowValue}>{t("used", used)}</span>
			{reset ? <span className={styles.windowReset}>{reset}</span> : null}
		</div>
	);
}

export function UsageScreen(_props: AppProps) {
	const { t } = useMessages(messages);
	const hold = useHeld(UsageObject, {}, READ);
	const held = hold.kind === "ready" ? hold.held : undefined;
	const action = useAction(held);
	const [rows, setRows] = useState<readonly UsageProviderRow[] | null>(null);
	const load = useEffectEvent(async (refresh: boolean) => {
		if (held === undefined) return;
		const result = await action.run((ctx) => held.plain.snapshot({ refresh }, ctx));
		if (result.kind === "done") setRows(result.value);
	});
	useEffect(() => {
		if (held !== undefined && rows === null) void load(false);
	}, [held, rows]);
	if (hold.kind === "failed") return <ErrorLine text={hold.error} />;
	return (
		<Stack gap="medium">
			<Stack direction="row" align="center" gap="small" wrap="wrap">
				<Heading level={2}>{t("title")}</Heading>
				<Button
					hierarchy="secondary"
					density="compact"
					pending={action.pending}
					disabled={held === undefined}
					onClick={() => void load(true)}
				>
					{t("refresh")}
				</Button>
			</Stack>
			<ErrorLine text={action.error} />
			{rows === null ? (
				<Text>{t("loading")}</Text>
			) : (
				<Stack gap="small">
					{rows.map((row) => (
						<Card key={row.provider} data-usage-provider={row.provider}>
							<Stack gap="xSmall">
								<Text><strong>{row.label}</strong></Text>
								{row.windows.length === 0 ? (
									<Text>{row.error ? `${t("providerError")}: ${row.error}` : t("noWindows")}</Text>
								) : (
									row.windows.map((window) => (
										<UsageWindowBar
											key={`${window.label}-${window.resetsAt ?? window.resetsIn ?? ""}`}
											window={window}
											t={t as never}
										/>
									))
								)}
								{row.windows.length > 0 && row.error ? <Text>{`${t("providerError")}: ${row.error}`}</Text> : null}
							</Stack>
						</Card>
					))}
				</Stack>
			)}
		</Stack>
	);
}
