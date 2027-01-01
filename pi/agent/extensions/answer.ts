/**
 * /answer — answer the questions the assistant just asked without retyping them.
 *
 * 1. `/answer` (or ctrl+.) reads the last assistant message
 * 2. one small model call extracts its open questions as JSON
 * 3. each question opens a plain input dialog, or a select dialog when the
 *    message offered choices
 * 4. the answers are sent back as one "answers" message and a turn starts
 *
 * Left out on purpose: draft files, a custom TUI, and the extraction-model
 * ladder. Set PI_ANSWER_MODEL=provider/model to route the extraction call to a
 * cheaper model; otherwise the session model is used.
 */
import { parseJsonWithRepair, type Api, type Model, type UserMessage } from "@earendil-works/pi-ai";
import type { ExtensionAPI, ExtensionContext, ModelRegistry } from "@earendil-works/pi-coding-agent";

export interface ExtractedQuestion {
	question: string;
	context?: string;
	options?: string[];
}

export interface ExtractionResult {
	questions: ExtractedQuestion[];
}

type ExtractionOutcome =
	| { ok: true; questions: ExtractedQuestion[] }
	| { ok: false; message: string };

const SYSTEM_PROMPT = `You are a question extractor. Given text from a conversation, extract any questions that need answering.

Output a JSON object with this structure:
{
  "questions": [
    {
      "question": "The question text",
      "context": "Optional context that helps answer the question",
      "options": ["Optional", "choice", "list"]
    }
  ]
}

Rules:
- Extract all questions that require user input
- Skip rhetorical questions and questions already answered in the conversation
- Skip questions inside code blocks, quoted text, or examples
- Keep questions in the order they appeared
- Be concise with question text
- Include context only when it provides essential information for answering
- For multiple-choice questions, include an options array with 2-6 concise choices. Omit options for free-form questions.
- If no questions are found, return {"questions": []}`;

const OTHER_CHOICE = "⌨  none of these — type an answer";

export function toExtractedQuestion(value: unknown): ExtractedQuestion | null {
	if (typeof value !== "object" || value === null) {
		return null;
	}
	const record = value as Record<string, unknown>;
	const question = record.question;
	const context = record.context;
	if (typeof question !== "string" || question.trim().length === 0) {
		return null;
	}
	if (context !== undefined && context !== null && typeof context !== "string") {
		return null;
	}
	let options: string[] | undefined;
	if (Array.isArray(record.options)) {
		const cleaned = record.options
			.filter((o): o is string => typeof o === "string" && o.trim().length > 0)
			.map((o) => o.trim())
			.slice(0, 6);
		if (cleaned.length >= 2) {
			options = cleaned;
		}
	}
	const result: ExtractedQuestion =
		typeof context === "string" && context.length > 0 ? { question, context } : { question };
	if (options) {
		result.options = options;
	}
	return result;
}

function toExtractionResult(value: unknown): ExtractionResult | null {
	if (typeof value !== "object" || value === null) {
		return null;
	}
	const record = value as Record<string, unknown>;
	if (!Array.isArray(record.questions)) {
		return null;
	}
	const questions: ExtractedQuestion[] = [];
	for (const entry of record.questions) {
		const question = toExtractedQuestion(entry);
		if (!question) {
			return null;
		}
		questions.push(question);
	}
	return { questions };
}

/** Parse the model's JSON, tolerating fences and prose around the object. */
export function parseExtractionResult(text: string): ExtractionResult | null {
	const candidates: string[] = [];
	const fenced = text.match(/```(?:json)?\s*([\s\S]*?)```/);
	if (fenced) {
		candidates.push(fenced[1].trim());
	}
	const trimmed = text.trim();
	candidates.push(trimmed);

	const firstBrace = trimmed.indexOf("{");
	const lastBrace = trimmed.lastIndexOf("}");
	if (firstBrace !== -1 && lastBrace > firstBrace) {
		candidates.push(trimmed.slice(firstBrace, lastBrace + 1));
	}

	for (const candidate of candidates) {
		try {
			const result = toExtractionResult(parseJsonWithRepair<unknown>(candidate));
			if (result) {
				return result;
			}
		} catch {
			// Try the next candidate.
		}
	}

	return null;
}

/** The configured extraction model, else the session model. */
async function extractionModel(
	ctx: ExtensionContext,
	registry: ModelRegistry,
): Promise<{ ok: true; model: Model<Api> } | { ok: false; message: string }> {
	const spec = process.env.PI_ANSWER_MODEL?.trim();
	if (spec) {
		const slash = spec.indexOf("/");
		if (slash > 0 && slash < spec.length - 1) {
			const model = registry.find(spec.slice(0, slash), spec.slice(slash + 1));
			const auth = model ? await registry.getApiKeyAndHeaders(model) : null;
			if (model && auth?.ok) {
				return { ok: true, model };
			}
		}
	}
	if (!ctx.model) {
		return { ok: false, message: "No model selected" };
	}
	return { ok: true, model: ctx.model };
}

export async function extractQuestions(ctx: ExtensionContext, text: string): Promise<ExtractionOutcome> {
	const picked = await extractionModel(ctx, ctx.modelRegistry);
	if (!picked.ok) {
		return { ok: false, message: picked.message };
	}
	const auth = await ctx.modelRegistry.getApiKeyAndHeaders(picked.model);
	if (auth.ok === false) {
		return { ok: false, message: auth.error };
	}

	const message: UserMessage = {
		role: "user",
		content: [{ type: "text", text }],
		timestamp: Date.now(),
	};
	// streamSimple, not complete: pi routes a virtual model (a blended pool) to a
	// physical one for this "direct" call, while complete() would stream the
	// unrouted virtual id and fail with "must be routed before streaming".
	const response = await ctx.modelRegistry
		.streamSimple(picked.model, { systemPrompt: SYSTEM_PROMPT, messages: [message] })
		.result();

	if (response.stopReason === "error") {
		return { ok: false, message: response.errorMessage ?? "question extraction failed" };
	}
	const raw = response.content
		.filter((c): c is { type: "text"; text: string } => c.type === "text")
		.map((c) => c.text)
		.join("\n");
	const parsed = parseExtractionResult(raw);
	if (!parsed) {
		return { ok: false, message: "question extraction returned invalid JSON" };
	}
	return { ok: true, questions: parsed.questions };
}

export function lastAssistantText(
	ctx: ExtensionContext,
): { ok: true; text: string } | { ok: false; message: string } {
	const branch = ctx.sessionManager.getBranch();
	for (let i = branch.length - 1; i >= 0; i--) {
		const entry = branch[i];
		if (entry.type !== "message") {
			continue;
		}
		const message = entry.message;
		if (!("role" in message) || message.role !== "assistant") {
			continue;
		}
		if (message.stopReason !== "stop") {
			return { ok: false, message: `Last assistant message incomplete (${message.stopReason})` };
		}
		const parts = message.content
			.filter((c): c is { type: "text"; text: string } => c.type === "text")
			.map((c) => c.text);
		const text = parts.join("\n");
		if (text.trim().length > 0) {
			return { ok: true, text };
		}
	}
	return { ok: false, message: "No assistant messages found" };
}

export function formatAnswers(questions: ExtractedQuestion[], answers: string[]): string {
	return questions
		.map((question, index) => `Q: ${question.question}\nA: ${answers[index]?.trim() || "(no answer)"}`)
		.join("\n\n");
}

async function askOne(ctx: ExtensionContext, question: ExtractedQuestion): Promise<string | undefined> {
	const title = question.context ? `${question.question}\n\n${question.context}` : question.question;
	if (!question.options) {
		return await ctx.ui.input(title);
	}
	const picked = await ctx.ui.select(title, [...question.options, OTHER_CHOICE]);
	if (picked === undefined || picked !== OTHER_CHOICE) {
		return picked;
	}
	return await ctx.ui.input(title);
}

export default function answer(pi: ExtensionAPI): void {
	const answerHandler = async (ctx: ExtensionContext) => {
		if (ctx.mode !== "tui") {
			ctx.ui.notify("answer requires interactive mode", "error");
			return;
		}

		const source = lastAssistantText(ctx);
		if (!source.ok) {
			ctx.ui.notify(source.message, "error");
			return;
		}

		ctx.ui.notify("answer: extracting questions...", "info");
		let extracted: ExtractionOutcome;
		try {
			extracted = await extractQuestions(ctx, source.text);
		} catch (error) {
			const message = error instanceof Error ? error.message : String(error);
			ctx.ui.notify(`Question extraction failed: ${message}`, "error");
			return;
		}
		if (!extracted.ok) {
			ctx.ui.notify(`Question extraction failed: ${extracted.message}`, "error");
			return;
		}
		if (extracted.questions.length === 0) {
			ctx.ui.notify("No questions found in the last message", "info");
			return;
		}

		const answers: string[] = [];
		for (const question of extracted.questions) {
			const answer = await askOne(ctx, question);
			if (answer === undefined) {
				ctx.ui.notify("Cancelled", "info");
				return;
			}
			answers.push(answer);
		}

		// details carries the structured pairs for tooling; the model reads content.
		pi.sendMessage(
			{
				customType: "answers",
				content:
					"I answered your questions in the following way:\n\n" +
					formatAnswers(extracted.questions, answers),
				display: true,
				details: {
					answers: extracted.questions.map((question, index) => ({
						question: question.question,
						answer: answers[index]?.trim() ?? "",
					})),
				},
			},
			{ triggerTurn: true },
		);
	};

	// Tell the model what customType "answers" messages are (the /answer flow
	// re-injects answers as a user-style message).
	pi.on("before_agent_start", (event, _ctx) => {
		const note =
			'A message with customType "answers" (content typically starts with "I answered your questions in the following way:") contains the user\'s answers to questions you asked. Treat it as authoritative user input and continue your work accordingly.';
		const existing = event.systemPromptOptions.appendSystemPrompt;
		event.systemPromptOptions.appendSystemPrompt = existing ? `${existing}\n${note}` : note;
	});

	pi.registerCommand("answer", {
		description: "Extract questions from last assistant message into interactive Q&A",
		handler: (_args, ctx) => answerHandler(ctx),
	});

	pi.registerShortcut("ctrl+.", {
		description: "Extract and answer questions",
		handler: answerHandler,
	});
}
