// The only pi-tui helper this Roam plugin still needs after the TUI render
// module (render.ts, never referenced here) was dropped.
export function stripTerminalSequences(text: string): string {
	return text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "");
}
