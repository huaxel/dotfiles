/**
 * Pure policy for go-on auto mode, ported from @juanbenjumea/pi-go-on.
 */
export const GO_ON = `Continue autonomously toward the outcome I originally asked for. First check what is already complete and what remains; do not repeat completed work. Choose the single highest-value next step that advances that outcome, and carry it through verification. Treat the outcome and explicit deliverables as requirements, but don't assume the proposed means are; if they seem ineffective, choose a better route within scope. Preserve creative intent. Deepen, don't enlarge: challenge consequential assumptions against primary evidence, use concrete domain-appropriate methods, and seek an independent or reproducible check where useful. Borrow another field's technique only when it addresses a specific weakness; don't role-play experts or add deliverables for their own sake. Keep the original scope and constraints: do not broaden the task, manufacture work, or materially change scope, cost, risk, or commitments without approval. Do not take irreversible/high-impact actions (such as deleting data, publishing, deploying, committing, or pushing) without explicit authorization. If blocked or a decision/approval is genuinely needed, stop and state the specific blocker. Otherwise keep going until the outcome is complete or no useful in-scope step remains, then summarize what you did and what remains.`;
export const MAX_NUDGES = 15;
export const VERBAL_PASSES = 1;

const DONE_PHRASE =
	/\b(?:all done|done here|done with everything|everything['’]?s done|task complete|tasks complete|i['’]?m done|i am done|that['’]?s (?:it|all)|that is all|nothing (?:else|more|left)(?: to do)?|no further (?:work|tasks|steps))\b[.!?]*$/i;
const SUBJECT_DONE_PHRASE =
	/^(?:(?:the|all) )?(?:task|tasks|work|changes|implementation|request|refactor|job|project|goal|deliverable|assignment|everything) (?:is|are|was|were|has been|have been) (?:done|complete|completed|finished|all set|wrapped up)[.!?]*$/i;
const STANDALONE_DONE_PHRASE = /^(?:done|finished|completed|complete|all set|wrapped up)[.!?]*$/i;
const NEGATED_DONE_PHRASE =
	/\b(?:not|never|isn['’]?t|is not|wasn['’]?t|was not|aren['’]?t|are not|weren['’]?t|were not|haven['’]?t|have not|hasn['’]?t|has not|don['’]?t|do not)\b[^.,;!?\n]*\b(?:done(?: here| with everything)?|complete|completed|finished|all set|wrapped up)\b[.!?]*$/i;

export function declaresCompletion(text: string): boolean {
	const normalized = text.trim();
	if (NEGATED_DONE_PHRASE.test(normalized)) return false;
	return (
		DONE_PHRASE.test(normalized) ||
		SUBJECT_DONE_PHRASE.test(normalized) ||
		STANDALONE_DONE_PHRASE.test(normalized)
	);
}

export type GoOnCommand =
	| { readonly action: "on"; readonly reply: string }
	| { readonly action: "off"; readonly reply: string }
	| { readonly action: "toggle"; readonly reply: string };

export function parseGoOnCommand(text: string): GoOnCommand | undefined {
	const trimmed = text.trim().toLowerCase();
	if (trimmed === "/go-on mode") return { action: "on", reply: GO_ON };
	if (trimmed === "/go-on-mode" || trimmed === "/go-on-mode on") return { action: "toggle", reply: GO_ON };
	if (trimmed === "/go-on-mode off") return { action: "off", reply: "[go-on auto mode stopped]" };
	return undefined;
}

export interface GoOnState {
	armed: boolean;
	nudges: number;
	verbalStreak: number;
	toolsSinceSettle: boolean;
}

export function freshState(): GoOnState {
	return { armed: false, nudges: 0, verbalStreak: 0, toolsSinceSettle: false };
}

export type GoOnDecision =
	| { readonly kind: "disarm"; readonly reason: string }
	| { readonly kind: "continue" };

export function decideAfterAnswer(
	state: GoOnState,
	info: { readonly text: string; readonly stopReason?: string },
): GoOnDecision {
	if (!state.armed) return { kind: "disarm", reason: "not armed" };
	if (info.stopReason === "aborted") return { kind: "disarm", reason: "you stopped the agent" };
	if (info.stopReason === "error") return { kind: "disarm", reason: "agent errored" };
	if (declaresCompletion(info.text)) return { kind: "disarm", reason: "agent says it's done" };
	const didWork = state.toolsSinceSettle || info.stopReason === "toolUse" || info.stopReason === "length";
	if (didWork) {
		state.verbalStreak = 0;
	} else {
		if (state.verbalStreak >= VERBAL_PASSES) return { kind: "disarm", reason: "no work after repeated nudges" };
		state.verbalStreak += 1;
	}
	state.toolsSinceSettle = false;
	if (state.nudges >= MAX_NUDGES) return { kind: "disarm", reason: `nudge cap reached (${MAX_NUDGES})` };
	return { kind: "continue" };
}
