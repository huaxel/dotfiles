import path from "node:path";
import crypto from "node:crypto";
import {
	formatTodoId,
	isTodoClosed,
	parseJsonObject,
	parseTodoContent,
	serializeTodo,
	splitFrontMatter,
	sortTodos,
	todoIdFromFilename,
	validateTodoFields,
	validateTodoId,
	type TodoFrontMatter,
	type TodoLockOwner,
	type TodoRecord,
	type TodoResult,
} from "../store.ts";

type Result<T> = { ok: true; value: T } | { ok: false; error?: unknown };

export interface RemoteEnv {
	id: string;
	cwd: string;
	absolutePath(path: string, context: unknown): Promise<Result<string>>;
	joinPath(parts: string[], context: unknown): Promise<Result<string>>;
	readTextFile(path: string, context: unknown): Promise<Result<string>>;
	writeFile(path: string, content: string | Uint8Array, context: unknown): Promise<Result<void>>;
	listDir(path: string, context: unknown): Promise<Result<Array<{ name: string; kind: string; mtimeMs: number; size: number }>>>;
	fileInfo(path: string, context: unknown): Promise<Result<{ name: string; kind: string; mtimeMs: number; size: number }>>;
	createDir(path: string, options: { recursive?: boolean } | undefined, context: unknown): Promise<Result<void>>;
	remove(path: string, options: { recursive?: boolean; force?: boolean } | undefined, context: unknown): Promise<Result<void>>;
	renameFile(sourcePath: string, destinationPath: string, context: unknown): Promise<Result<void>>;
	exists(path: string, context: unknown): Promise<Result<boolean>>;
}

const LOCK_TTL_MS = 30 * 60 * 1000;

function unwrap<T>(result: Result<T>, what: string): T {
	if (!result.ok) {
		const error = result.error as { message?: string } | undefined;
		throw new Error(`${what}: ${error?.message ?? String(result.error ?? "remote filesystem error")}`);
	}
	return result.value;
}

async function safeExists(env: RemoteEnv, p: string, context: unknown): Promise<boolean> {
	const result = await env.exists(p, context);
	return result.ok && result.value;
}

export async function remoteTodosDir(env: RemoteEnv, cwd: string, context: unknown): Promise<string> {
	const override = process.env.PI_TODO_PATH?.trim();
	const target = override ? path.resolve(cwd, override) : path.join(cwd, ".pi", "todos");
	return unwrap(await env.absolutePath(target, context), "resolve todo directory");
}

async function readRecord(env: RemoteEnv, dir: string, id: string, context: unknown): Promise<TodoRecord | null> {
	const file = path.join(dir, `${id}.md`);
	const result = await env.readTextFile(file, context);
	if (!result.ok) return null;
	return parseTodoContent(result.value, id);
}

async function writeRecord(env: RemoteEnv, dir: string, todo: TodoRecord, context: unknown): Promise<void> {
	todo.updated_at = new Date().toISOString();
	unwrap(await env.createDir(dir, { recursive: true }, context), "create todo directory");
	unwrap(await env.writeFile(path.join(dir, `${todo.id}.md`), serializeTodo(todo), context), "write todo");
}

export async function listTodosRemote(env: RemoteEnv, dir: string, context: unknown): Promise<TodoFrontMatter[]> {
	const listing = await env.listDir(dir, context);
	if (!listing.ok) return [];
	const todos: TodoFrontMatter[] = [];
	for (const entry of listing.value) {
		const id = todoIdFromFilename(entry.name);
		if (!id || entry.kind !== "file") continue;
		const todo = await readRecord(env, dir, id, context);
		if (!todo) continue;
		const { body: _body, ...front } = todo;
		todos.push(front);
	}
	return sortTodos(todos);
}

async function acquireLock(
	env: RemoteEnv,
	dir: string,
	id: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<(() => Promise<void>) | { error: string }> {
	const lockDir = path.join(dir, `${id}.lock`);
	unwrap(await env.createDir(dir, { recursive: true }, context), "create todo directory");
	for (let attempt = 0; attempt < 2; attempt += 1) {
		const created = await env.createDir(lockDir, { recursive: false }, context);
		if (created.ok) {
			const token = crypto.randomBytes(16).toString("hex");
			const info = { id, pid: process.pid, token, session: owner.session ?? null, created_at: new Date().toISOString() };
			await env.writeFile(path.join(lockDir, "owner.json"), JSON.stringify(info, null, 2), context);
			return async () => {
				await env.remove(lockDir, { recursive: true, force: true }, context);
			};
		}
		const current = await env.fileInfo(lockDir, context);
		if (!current.ok) continue;
		if (Date.now() - current.value.mtimeMs <= LOCK_TTL_MS) {
			const holder = owner.session ? ` (session ${owner.session})` : "";
			return { error: `Todo ${formatTodoId(id)} is locked${holder}. Try again later.` };
		}
		if (!force) return { error: `Todo ${formatTodoId(id)} lock is stale; rerun with force to steal it.` };
		await env.remove(lockDir, { recursive: true, force: true }, context);
	}
	return { error: `Todo ${formatTodoId(id)} is locked. Try again later.` };
}

async function withRemoteLock<T>(
	env: RemoteEnv,
	dir: string,
	id: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
	fn: () => Promise<T>,
): Promise<T | { error: string }> {
	const release = await acquireLock(env, dir, id, owner, force, context);
	if (typeof release !== "function") return release;
	try {
		return await fn();
	} finally {
		await release();
	}
}

async function mutateRemote(
	env: RemoteEnv,
	dir: string,
	rawId: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
	fn: (todo: TodoRecord) => Promise<TodoResult>,
): Promise<TodoResult> {
	const validated = validateTodoId(rawId);
	if ("error" in validated) return validated;
	const { id } = validated;
	const result = await withRemoteLock(env, dir, id, owner, force, context, async () => {
		const todo = await readRecord(env, dir, id, context);
		if (!todo) return { error: `Todo ${formatTodoId(id)} not found` };
		return fn(todo);
	});
	return result as TodoResult;
}

function assignedElsewhere(todo: TodoRecord, owner: TodoLockOwner, force: boolean): boolean {
	return Boolean(todo.assigned_to_session) && todo.assigned_to_session !== owner.session && !force;
}

function assignedError(todo: TodoRecord, hint = "Use force to override."): { error: string } {
	return { error: `Todo ${formatTodoId(todo.id)} is assigned to session ${todo.assigned_to_session}. ${hint}` };
}

export async function createTodoRemote(
	env: RemoteEnv,
	dir: string,
	input: Pick<TodoRecord, "title"> & Partial<Pick<TodoRecord, "status" | "tags" | "body" | "due">>,
	owner: TodoLockOwner,
	context: unknown,
): Promise<TodoResult> {
	const fieldError = validateTodoFields(input);
	if (fieldError) return { error: fieldError };
	unwrap(await env.createDir(dir, { recursive: true }, context), "create todo directory");
	for (let attempt = 0; attempt < 10; attempt += 1) {
		const id = crypto.randomBytes(4).toString("hex");
		const file = path.join(dir, `${id}.md`);
		if (await safeExists(env, file, context)) continue;
		const todo: TodoRecord = {
			id,
			title: input.title,
			status: input.status?.trim().toLowerCase() ?? "open",
			tags: input.tags ?? [],
			body: input.body ?? "",
			due: input.due || undefined,
			created_at: new Date().toISOString(),
		};
		const result = await withRemoteLock(env, dir, id, owner, forceFalse(), context, async () => {
			if (await safeExists(env, file, context)) return null;
			await writeRecord(env, dir, todo, context);
			return todo;
		});
		if (result !== null) return result as TodoResult;
	}
	return { error: "Failed to generate unique todo id" };
}

function forceFalse(): boolean {
	return false;
}

export async function updateTodoRemote(
	env: RemoteEnv,
	dir: string,
	id: string,
	patch: { title?: string; status?: string; tags?: string[]; body?: string; due?: string },
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<TodoResult> {
	const fieldError = validateTodoFields(patch);
	if (fieldError) return { error: fieldError };
	return mutateRemote(env, dir, id, owner, force, context, async (todo) => {
		if (assignedElsewhere(todo, owner, force)) return assignedError(todo);
		if (patch.title !== undefined) todo.title = patch.title;
		if (patch.status !== undefined) todo.status = patch.status.trim().toLowerCase();
		if (patch.tags !== undefined) todo.tags = patch.tags;
		if (patch.body !== undefined) todo.body = patch.body;
		if (patch.due !== undefined) todo.due = patch.due || undefined;
		if (!todo.created_at) todo.created_at = new Date().toISOString();
		if (isTodoClosed(todo.status)) todo.assigned_to_session = undefined;
		await writeRecord(env, dir, todo, context);
		return todo;
	});
}

export async function appendTodoRemote(
	env: RemoteEnv,
	dir: string,
	id: string,
	text: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<TodoResult> {
	return mutateRemote(env, dir, id, owner, force, context, async (todo) => {
		if (assignedElsewhere(todo, owner, force)) return assignedError(todo);
		if (!text.trim()) return todo;
		const spacer = todo.body.trim() ? "\n\n" : "";
		todo.body = `${todo.body.replace(/\s+$/, "")}${spacer}${text.trim()}\n`;
		await writeRecord(env, dir, todo, context);
		return todo;
	});
}

export async function claimTodoRemote(
	env: RemoteEnv,
	dir: string,
	id: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<TodoResult> {
	return mutateRemote(env, dir, id, owner, force, context, async (todo) => {
		const session = owner.session;
		if (!session) return { error: `Todo ${formatTodoId(todo.id)} needs a session id to be claimed` };
		if (isTodoClosed(todo.status)) return { error: `Todo ${formatTodoId(todo.id)} is closed` };
		if (assignedElsewhere(todo, owner, force)) {
			return { error: `Todo ${formatTodoId(todo.id)} is already assigned to session ${todo.assigned_to_session}. Use force to override.` };
		}
		if (todo.assigned_to_session !== session) {
			todo.assigned_to_session = session;
			await writeRecord(env, dir, todo, context);
		}
		return todo;
	});
}

export async function releaseTodoRemote(
	env: RemoteEnv,
	dir: string,
	id: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<TodoResult> {
	return mutateRemote(env, dir, id, owner, force, context, async (todo) => {
		if (!todo.assigned_to_session) return todo;
		if (assignedElsewhere(todo, owner, force)) return assignedError(todo, "Use force to release.");
		todo.assigned_to_session = undefined;
		await writeRecord(env, dir, todo, context);
		return todo;
	});
}

export async function deleteTodoRemote(
	env: RemoteEnv,
	dir: string,
	id: string,
	owner: TodoLockOwner,
	force: boolean,
	context: unknown,
): Promise<TodoResult> {
	return mutateRemote(env, dir, id, owner, force, context, async (todo) => {
		if (assignedElsewhere(todo, owner, force)) return assignedError(todo);
		const trashDir = path.join(dir, ".trash");
		unwrap(await env.createDir(trashDir, { recursive: true }, context), "create trash");
		unwrap(await env.renameFile(path.join(dir, `${todo.id}.md`), path.join(trashDir, `${todo.id}-${Date.now()}.md`), context), "move todo to trash");
		return todo;
	});
}

export async function getTodoRemote(env: RemoteEnv, dir: string, rawId: string, context: unknown): Promise<TodoResult> {
	const validated = validateTodoId(rawId);
	if ("error" in validated) return validated;
	const todo = await readRecord(env, dir, validated.id, context);
	return todo ?? { error: `Todo ${formatTodoId(validated.id)} not found` };
}

export async function validateTodosRemote(
	env: RemoteEnv,
	dir: string,
	repair: boolean,
	context: unknown,
): Promise<{ issues: Array<{ id: string; problem: string }>; repaired: number; todos: TodoFrontMatter[] }> {
	const listing = await env.listDir(dir, context);
	const entries = listing.ok ? listing.value : [];
	const issues: Array<{ id: string; problem: string }> = [];
	let repaired = 0;
	for (const entry of entries) {
		const id = todoIdFromFilename(entry.name);
		if (!id || entry.kind !== "file") continue;
		const file = path.join(dir, entry.name);
		const result = await env.readTextFile(file, context);
		if (!result.ok) {
			issues.push({ id, problem: "unreadable" });
			continue;
		}
		const content = result.value;
		const { frontMatter } = splitFrontMatter(content);
		if (frontMatter && parseJsonObject(frontMatter) !== null) continue;
		issues.push({ id, problem: frontMatter ? "invalid JSON front matter" : "missing or broken JSON front matter" });
		if (!repair) continue;
		const backupDir = path.join(dir, ".trash", "backups");
		unwrap(await env.createDir(backupDir, { recursive: true }, context), "create backup dir");
		const backup = path.join(backupDir, `${id}-${new Date().toISOString().replace(/[:.]/g, "-")}.md`);
		unwrap(await env.renameFile(file, backup, context), "backup todo");
		const todo = parseTodoContent(content, id);
		if (!todo.body.trim()) todo.body = content;
		if (!todo.title) todo.title = "(untitled)";
		if (!todo.created_at) todo.created_at = new Date().toISOString();
		await writeRecord(env, dir, todo, context);
		repaired += 1;
	}
	return { issues, repaired, todos: repair ? await listTodosRemote(env, dir, context) : [] };
}
