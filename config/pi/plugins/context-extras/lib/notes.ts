/**
 * Bounded per-conversation working-notes ledger, ported from pi-context-bundle's projection_note.
 */
export const NOTE_KINDS = ["fact", "dead_end", "decision", "open"] as const;
export const MAX_NOTES = 10;
export const MAX_NOTE_CHARS = 200;

export interface WorkingNote {
	readonly kind: (typeof NOTE_KINDS)[number];
	readonly text: string;
}

export function notesText(notes: readonly WorkingNote[]): string | undefined {
	if (notes.length === 0) return undefined;
	return `<working-notes>\n${notes.map((note, index) => `${index + 1}. [${note.kind}] ${note.text}`).join("\n")}\n</working-notes>`;
}

export function listNotesText(notes: readonly WorkingNote[]): string {
	if (notes.length === 0) return "Working notes: none.";
	return `Working notes (${notes.length}):\n${notes.map((note, index) => `${index + 1}. [${note.kind}] ${note.text}`).join("\n")}`;
}

export type AddNoteResult = { readonly added: WorkingNote; readonly duplicate?: boolean } | { readonly error: string };

export function addNote(notes: WorkingNote[], kindRaw: string | undefined, textRaw: string | undefined): AddNoteResult {
	const kind = (kindRaw ?? "").trim().toLowerCase();
	if (!(NOTE_KINDS as readonly string[]).includes(kind)) {
		return { error: `projection_note kind must be one of: ${NOTE_KINDS.join(", ")}.` };
	}
	const text = (textRaw ?? "").trim();
	if (text.length === 0 || text.length > MAX_NOTE_CHARS) {
		return { error: `A working note must be 1 to ${MAX_NOTE_CHARS} characters.` };
	}
	if (notes.some((note) => note.kind === kind && note.text === text)) {
		return { added: { kind: kind as WorkingNote["kind"], text }, duplicate: true };
	}
	if (notes.length >= MAX_NOTES) {
		return { error: `Working notes are full (${MAX_NOTES}). Remove one with projection_note action "remove" and its index first.` };
	}
	const added: WorkingNote = { kind: kind as WorkingNote["kind"], text };
	notes.push(added);
	return { added };
}
