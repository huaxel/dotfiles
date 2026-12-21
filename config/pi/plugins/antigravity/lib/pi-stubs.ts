export type Theme = unknown;
export function stripTerminalSequences(text: string): string {
	return text.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, "");
}
export class Text {
	text: string;
	constructor(text = "") { this.text = text; }
	render(): string { return this.text; }
}
export function truncateToWidth(text: string, width: number): string {
	return text.length <= width ? text : text.slice(0, Math.max(0, width - 1)) + "…";
}
export function keyHint(_key: string, label: string): string { return label; }
