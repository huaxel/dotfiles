import { arr, bool, contribute, defineFacet, int, obj, oneOf, opt, str } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins, SessionSettings } from "@earendil-works/pi-roam/v1/worker/harness";
import { todosPlugin } from "./plugin.ts";
import {
	appendTodoRemote,
	claimTodoRemote,
	createTodoRemote,
	deleteTodoRemote,
	getTodoRemote,
	listTodosRemote,
	releaseTodoRemote,
	remoteTodosDir,
	updateTodoRemote,
	validateTodosRemote,
	type RemoteEnv,
} from "./lib/remote-store.ts";
import {
	appendTodoText,
	claimTodoAssignment,
	createTodo,
	deleteTodo,
	formatTodoId,
	getTodo,
	getTodoGitWarning,
	getTodosDir,
	listTodos,
	releaseTodoAssignment,
	selectTodos,
	serializeValidateResult,
	splitTodosByAssignment,
	updateTodo,
	validateTodoId,
	validateTodos,
	type TodoFrontMatter,
	type TodoRecord,
	type TodoResult,
} from "./store.ts";

const ACTIONS = ["list", "list-all", "get", "create", "update", "append", "delete", "claim", "release", "validate"] as const;

const TodoParams = obj({
	action: oneOf(...ACTIONS),
	id: opt(str()),
	title: opt(str()),
	status: opt(str()),
	tags: opt(arr(str())),
	body: opt(str()),
	tag: opt(str()),
	query: opt(str()),
	limit: opt(int({ min: 1 })),
	due: opt(str()),
	repair: opt(bool()),
	force: opt(bool()),
});

function serializeList(todos: TodoFrontMatter[]): string {
	const { assignedTodos, openTodos, closedTodos } = splitTodosByAssignment(todos);
	const json = (todo: TodoFrontMatter) => ({ ...todo, id: formatTodoId(todo.id) });
	return JSON.stringify(
		{ assigned: assignedTodos.map(json), open: openTodos.map(json), closed: closedTodos.map(json) },
		null,
		2,
	);
}

function serializeRecord(todo: TodoRecord): string {
	return JSON.stringify({ ...todo, id: formatTodoId(todo.id) }, null, 2);
}

function runRecordAction(
	todosDir: string,
	params: { action: (typeof ACTIONS)[number]; id?: string; title?: string; status?: string; tags?: string[]; body?: string; due?: string; force?: boolean },
	owner: { session?: string | null },
): Promise<TodoResult> | TodoResult {
	const force = Boolean(params.force);
	if (params.action === "create") {
		if (!params.title) return { error: "title required" };
		return createTodo(todosDir, { title: params.title, status: params.status, tags: params.tags, body: params.body, due: params.due }, owner);
	}
	if (!params.id) return { error: "id required" };
	switch (params.action) {
		case "get": {
			const validated = validateTodoId(params.id);
			if ("error" in validated) return validated;
			return getTodo(todosDir, validated.id) ?? { error: `Todo ${formatTodoId(validated.id)} not found` };
		}
		case "update":
			return updateTodo(todosDir, params.id, { title: params.title, status: params.status, tags: params.tags, body: params.body, due: params.due }, owner, force);
		case "append":
			return appendTodoText(todosDir, params.id, params.body ?? "", owner, force);
		case "claim":
			return claimTodoAssignment(todosDir, params.id, owner, force);
		case "release":
			return releaseTodoAssignment(todosDir, params.id, owner, force);
		case "delete":
			return deleteTodo(todosDir, params.id, owner, force);
		default:
			return { error: `unknown action ${params.action}` };
	}
}

function todoTool(getSessionFolder: () => string | undefined) {
	return defineTool({
		name: "todo",
		direct: true,
		description:
			"Manage file-based todos stored as markdown files under <project>/.pi/todos (override with PI_TODO_PATH), shared with the Pi TUI todo tool and project-todo CLI. " +
			"Actions: list, list-all, get, create, update, append, delete, claim, release, validate. " +
			"list/list-all accept optional filters: status (open, closed, or exact), tag, query (fuzzy text), limit. " +
			"Title is the short summary; body is long-form markdown notes (update replaces, append adds). " +
			"Todo ids are shown as TODO-<hex>; id parameters accept TODO-<hex> or the raw hex filename. " +
			"Claim tasks before working on them to avoid conflicts, and close them when complete.",
		parameters: TodoParams,
		execute: async (params, api, context) => {
			const env = api.env as RemoteEnv | undefined;
			const remote = env !== undefined && env.id !== "node:local";
			const cwd = getSessionFolder() ?? env?.cwd ?? process.cwd();
			const todosDir = remote ? await remoteTodosDir(env, cwd, context) : getTodosDir(cwd);
			const action = params.action;
			const ok = (text: string) => ({ output: [{ type: "text" as const, text }] });
			const fail = (text: string) => ({ output: [{ type: "text" as const, text }], isError: true });

			if (action === "list" || action === "list-all") {
				const status = params.status?.trim() || (action === "list" ? "open" : undefined);
				const todos = selectTodos(
					remote ? await listTodosRemote(env, todosDir, context) : await listTodos(todosDir),
					{ status, tag: params.tag, query: params.query, limit: params.limit },
				);
				const warning = remote ? undefined : await getTodoGitWarning(todosDir);
				const text = serializeList(todos);
				return ok(warning ? `${warning}\n\n${text}` : text);
			}

			if (action === "validate") {
				const outcome = remote
					? await validateTodosRemote(env, todosDir, Boolean(params.repair), context)
					: await validateTodos(todosDir, Boolean(params.repair));
				const warning = remote ? undefined : await getTodoGitWarning(todosDir);
				const text = serializeValidateResult(outcome);
				return ok(warning ? `${warning}\n\n${text}` : text);
			}

			const owner = { session: String(api.conversationId) };
			let result;
			if (remote) {
				const force = Boolean(params.force);
				if (action === "get") {
					result = params.id ? await getTodoRemote(env, todosDir, params.id, context) : { error: "id required" };
				} else if (action === "create") {
					result = params.title
						? await createTodoRemote(env, todosDir, { title: params.title, status: params.status, tags: params.tags, body: params.body, due: params.due }, owner, context)
						: { error: "title required" };
				} else if (!params.id) {
					result = { error: "id required" };
				} else if (action === "update") {
					result = await updateTodoRemote(env, todosDir, params.id, { title: params.title, status: params.status, tags: params.tags, body: params.body, due: params.due }, owner, force, context);
				} else if (action === "append") {
					result = await appendTodoRemote(env, todosDir, params.id, params.body ?? "", owner, force, context);
				} else if (action === "claim") {
					result = await claimTodoRemote(env, todosDir, params.id, owner, force, context);
				} else if (action === "release") {
					result = await releaseTodoRemote(env, todosDir, params.id, owner, force, context);
				} else if (action === "delete") {
					result = await deleteTodoRemote(env, todosDir, params.id, owner, force, context);
				} else {
					result = { error: `unknown action ${action}` };
				}
			} else {
				result = await runRecordAction(todosDir, { ...params, id: params.id }, owner);
			}
			if (result === null || typeof result !== "object" || "error" in result) return fail((result as { error?: string })?.error ?? "unknown error");
			return ok(serializeRecord(result));
		},
	});
}

export default defineFacet((host) => {
	contribute(host, todosPlugin.id("worker"), (part) => {
		const settings = part.registry(SessionSettings);
		const getSessionFolder = () => {
			const s = settings.value;
			if (!s || !s.known) return undefined;
			const own = s.conversations.get(s.main)?.location;
			const location = own === undefined ? s.location : own;
			return location?.folder;
		};
		part.contribute(HarnessPlugins, [defineExtension({ name: todosPlugin.id("agent"), tools: [todoTool(getSessionFolder)] })]);
	});
});
