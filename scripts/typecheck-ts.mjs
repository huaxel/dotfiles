#!/usr/bin/env node
// Typecheck repo TypeScript against the real declaration files shipped with
// the installed Pi runtimes, so errors are judged by the same API the code
// runs against instead of hand-maintained stubs.
//
//   node scripts/typecheck-ts.mjs extensions  -> pi/agent/extensions/*.ts vs
//                                               @earendil-works/pi-coding-agent
//   node scripts/typecheck-ts.mjs plugins     -> config/pi/plugins/**/*.ts{,x} vs
//                                               @earendil-works/pi-roam
//
// Extensions must be clean. Plugins also carry a checked-in baseline of type
// errors (scripts/typecheck/plugins-baseline.txt, empty now that the existing
// errors were fixed): the gate fails on any error beyond it and reports when
// fixes shrink it. `--update-baseline` rewrites it after fixing or intentionally
// accepting errors; `--list` prints the current errors with their locations.
//
// Both runtimes live outside the repo (Pi TUI install, Pi Roam app runtime), so
// a host without them skips with a warning unless CI=true, matching
// test-pi-extensions and the other optional-tool checks in the justfile.
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const BASELINE = path.join(ROOT, "scripts", "typecheck", "plugins-baseline.txt");
const isCI = process.env.CI === "true";

function warn(msg) {
	console.warn(`  ⚠️  ${msg}`);
}

function skip(msg) {
	if (isCI) {
		console.error(`  ❌ ${msg} (required in CI)`);
		process.exit(1);
	}
	warn(`${msg} — skipping`);
	process.exit(0);
}

function fail(msg, detail) {
	console.error(`  ❌ ${msg}`);
	if (detail) console.error(detail.trimEnd().split("\n").map((line) => `     ${line}`).join("\n"));
	process.exit(1);
}

function haveTsc() {
	return spawnSync("tsc", ["--version"], { stdio: "ignore" }).status === 0;
}

function filesUnder(dir, exts, out = []) {
	let entries;
	try {
		entries = fs.readdirSync(dir, { withFileTypes: true });
	} catch {
		return out;
	}
	entries.sort((a, b) => a.name.localeCompare(b.name));
	for (const entry of entries) {
		const full = path.join(dir, entry.name);
		if (entry.isDirectory()) {
			filesUnder(full, exts, out);
		} else if (entry.isFile() && !entry.name.endsWith(".d.ts") && exts.some((ext) => entry.name.endsWith(ext))) {
			out.push(full);
		}
	}
	return out;
}

/** Bare module specifiers imported by files (relative and node: imports excluded). */
function bareSpecifiers(files) {
	const specs = new Set();
	const re = /(?:from|import)\s*\(?\s*["']([^"']+)["']/g;
	for (const file of files) {
		const text = fs.readFileSync(file, "utf8");
		for (const match of text.matchAll(re)) {
			const spec = match[1];
			if (spec.startsWith(".") || spec.startsWith("/") || spec.startsWith("node:") || spec.startsWith("data:")) continue;
			if (!/^(?:@[\w.-]+\/)?[\w.-]+(?:\/[\w./-]+)?$/.test(spec)) continue;
			specs.add(spec);
		}
	}
	return [...specs].sort();
}

/** Follow a package.json `exports` condition object to its first string entry. */
function pickCondition(entry) {
	if (typeof entry === "string") return entry;
	if (!entry || typeof entry !== "object") return null;
	const keys = Object.keys(entry);
	const ordered = ["types", ...keys.filter((key) => key !== "types")];
	for (const key of ordered) {
		const picked = pickCondition(entry[key]);
		if (picked) return picked;
	}
	return null;
}

/** Resolve a subpath of a package to an existing file, preferring declaration entries. */
function resolveInPackage(pkgDir, sub) {
	let pkg;
	try {
		pkg = JSON.parse(fs.readFileSync(path.join(pkgDir, "package.json"), "utf8"));
	} catch {
		return null;
	}
	const exists = (rel) =>
		typeof rel === "string" && fs.existsSync(path.join(pkgDir, rel)) && !fs.statSync(path.join(pkgDir, rel)).isDirectory();
	const result = (rel) => (exists(rel) ? path.join(pkgDir, rel) : null);
	const exportsField = pkg.exports;
	if (typeof exportsField === "string") {
		return sub === "." ? result(exportsField) : null;
	}
	if (exportsField && typeof exportsField === "object") {
		if (sub in exportsField) return result(pickCondition(exportsField[sub]));
		for (const [key, value] of Object.entries(exportsField)) {
			if (!key.includes("*")) continue;
			const [prefix, suffix] = key.split("*");
			if (sub.startsWith(prefix) && sub.endsWith(suffix)) {
				const star = sub.slice(prefix.length, suffix ? sub.length - suffix.length : undefined);
				const hit = pickCondition(value);
				if (hit !== null) {
					const resolved = result(hit.replaceAll("*", star));
					if (resolved) return resolved;
				}
			}
		}
	}
	for (const key of ["types", "main"]) {
		if (sub === "." && typeof pkg[key] === "string") {
			const resolved = result(pkg[key]);
			if (resolved) return resolved;
		}
	}
	return null;
}

const isDeclaration = (file) => /\.d\.[cm]?ts$/.test(file);

/**
 * Resolve a bare specifier to its declaration entry from a node_modules
 * directory. A package without bundled declarations (react ships plain JS;
 * its types live in @types/react) must map to the @types entry: mapping to the
 * JS file silently drops the library's types and breaks JSX prop checking.
 */
function resolveSpecifier(nodeModules, spec) {
	const parts = spec.split("/");
	const name = spec.startsWith("@") ? parts.slice(0, 2).join("/") : parts[0];
	const rest = spec.startsWith("@") ? parts.slice(2) : parts.slice(1);
	const sub = "." + (rest.length ? "/" + rest.join("/") : "");
	const typeName = name.startsWith("@") ? `@types/${name.slice(1).replace("/", "__")}` : `@types/${name}`;
	const own = resolveInPackage(path.join(nodeModules, name), sub);
	if (own && isDeclaration(own)) return own;
	const types = resolveInPackage(path.join(nodeModules, typeName), sub);
	if (types) return types;
	return own;
}

function pathsMap(nodeModules, specs) {
	const paths = {};
	for (const spec of specs) {
		const resolved = resolveSpecifier(nodeModules, spec);
		if (resolved) paths[spec] = [resolved];
	}
	return paths;
}

function runTsc({ files, paths, typeRoots, compilerOptions, shims = [] }) {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), "typecheck-ts-"));
	const configPath = path.join(dir, "tsconfig.json");
	const shimFiles = shims.map((text, index) => {
		const file = path.join(dir, `shim${index}.d.ts`);
		fs.writeFileSync(file, text);
		return file;
	});
	const config = {
		compilerOptions: {
			target: "ES2024",
			lib: ["ES2024", "DOM", "DOM.Iterable"],
			noEmit: true,
			skipLibCheck: true,
			allowImportingTsExtensions: true,
			types: ["node"],
			typeRoots,
			paths,
			...compilerOptions,
		},
		files: [...files, ...shimFiles],
	};
	try {
		fs.writeFileSync(configPath, JSON.stringify(config, null, 1));
		const result = spawnSync("tsc", ["--noEmit", "-p", configPath], {
			cwd: ROOT,
			encoding: "utf8",
			maxBuffer: 64 * 1024 * 1024,
		});
		if (result.error) fail(`could not run tsc: ${result.error.message}`);
		return { status: result.status ?? 1, output: `${result.stdout ?? ""}${result.stderr ?? ""}` };
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
}

function latestManagedPiRoot() {
	const releases = path.join(ROOT, "pi", "agent", "install", "releases");
	let names = [];
	try {
		names = fs.readdirSync(releases);
	} catch {
		names = [];
	}
	const sorted = names
		.filter((name) => fs.existsSync(path.join(releases, name, "node_modules", "@earendil-works", "pi-coding-agent", "package.json")))
		.sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
	if (sorted.length) return path.join(releases, sorted.at(-1), "node_modules");
	const globalRoot = spawnSync("npm", ["root", "-g"], { encoding: "utf8" }).stdout?.trim();
	if (globalRoot) {
		const candidate = path.join(globalRoot, "@earendil-works", "pi-coding-agent");
		if (fs.existsSync(path.join(candidate, "package.json"))) return globalRoot;
	}
	return null;
}

function checkExtensions() {
	const nodeModules = latestManagedPiRoot();
	if (!nodeModules) {
		skip("No installed Pi agent found for extension type declarations (pi/agent/install/releases or global npm)");
	}
	const files = filesUnder(path.join(ROOT, "pi", "agent", "extensions"), [".ts", ".tsx"]);
	if (!files.length) skip("No extension TypeScript found");
	const paths = pathsMap(nodeModules, bareSpecifiers(files));
	const { status, output } = runTsc({
		files,
		paths,
		typeRoots: [path.join(nodeModules, "@types")],
		compilerOptions: {
			strict: true,
			module: "NodeNext",
			moduleResolution: "NodeNext",
			jsx: "react-jsx",
		},
	});
	if (status !== 0) fail(`extensions typecheck failed (${files.length} files)`, output);
	console.log(`  ✅ Extensions typecheck clean (${files.length} files)`);
}

function roamNodeModulesCandidates() {
	const home = os.homedir();
	const data = process.env.XDG_DATA_HOME || path.join(home, ".local", "share");
	const candidates = [];
	const enclosingNodeModules = (start) => {
		let dir = start;
		while (dir !== path.dirname(dir)) {
			if (path.basename(dir) === "node_modules") return dir;
			dir = path.dirname(dir);
		}
		return null;
	};
	if (process.env.PI_ROAM_NODE_MODULES) candidates.push(process.env.PI_ROAM_NODE_MODULES);
	if (process.env.PI_ROAM_PACKAGE) {
		const dir = enclosingNodeModules(process.env.PI_ROAM_PACKAGE);
		if (dir) candidates.push(dir);
	}
	const onPath = spawnSync("sh", ["-c", "command -v pi-roam"], { encoding: "utf8" }).stdout?.trim();
	if (onPath) {
		const dir = enclosingNodeModules(path.dirname(fs.realpathSync(onPath)));
		if (dir) candidates.push(dir);
	}
	for (const runtimeRoot of [
		path.join(home, "Library", "Application Support", "Pi", "runtime"),
		path.join(data, "Pi", "runtime"),
		path.join(data, "pi", "runtime"),
	]) {
		let hashes = [];
		try {
			hashes = fs.readdirSync(runtimeRoot);
		} catch {
			hashes = [];
		}
		for (const hash of hashes) candidates.push(path.join(runtimeRoot, hash, "pi-roam", "node_modules"));
	}
	candidates.push(path.join(data, "pi-roam", "node_modules"));
	return [...new Set(candidates)].filter((dir) => {
		try {
			return fs.existsSync(path.join(dir, "@earendil-works", "pi-roam", "package.json"));
		} catch {
			return false;
		}
	});
}

function readBaseline() {
	const counts = new Map();
	let text;
	try {
		text = fs.readFileSync(BASELINE, "utf8");
	} catch {
		return counts;
	}
	for (const line of text.split(/\r?\n/)) {
		if (!line || line.startsWith("#")) continue;
		const match = /^(\d+)\t(.+)$/.exec(line);
		if (match) counts.set(match[2], Number(match[1]));
	}
	return counts;
}

function writeBaseline(counts) {
	const lines = [
		"# Known plugin type errors (ratchet: keep empty; new entries are regressions).",
		"# Format: <count>\\t<file> :: TS<code> :: <message>",
		"# Regenerate after fixing or intentionally accepting errors:",
		"#   node scripts/typecheck-ts.mjs plugins --update-baseline",
		...[...counts.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([key, count]) => `${count}\t${key}`),
	];
	fs.mkdirSync(path.dirname(BASELINE), { recursive: true });
	fs.writeFileSync(BASELINE, lines.join("\n") + "\n");
}

function parseErrors(output) {
	const counts = new Map();
	const samples = new Map();
	for (const line of output.split(/\r?\n/)) {
		const match = /^(.+?)\(\d+,\d+\): error (TS\d+): (.*)$/.exec(line);
		if (!match) continue;
		const file = match[1].replace(/\\/g, "/");
		const key = `${file} :: ${match[2]} :: ${match[3]}`;
		counts.set(key, (counts.get(key) ?? 0) + 1);
		if (!samples.has(key)) samples.set(key, line);
	}
	return { counts, samples };
}

function checkPlugins(updateBaseline, listErrors) {
	const candidates = roamNodeModulesCandidates();
	if (!candidates.length) {
		// A Pi Roam *runtime* is a desktop/CLI app artifact. The npm tarball at the
		// same version does not stand in for it: against `@earendil-works/pi-roam`
		// 1.12.0 from npm the provider contract demands `thinkingLevels` on every
		// model row, which the app runtime's build does not (measured 2027-01-01,
		// on the same machine that passes against the runtime). So this check needs
		// a Pi Roam install, and a CI workflow cannot provide one — say that
		// instead of passing quietly or failing CI for a missing dependency.
		warn("No installed Pi Roam runtime found — plugin type declarations unchecked " +
			"(needs a Pi Roam install; the npm tarball's typings differ)");
		return;
	}
	const nodeModules = candidates[0];
	const files = filesUnder(path.join(ROOT, "config", "pi", "plugins"), [".ts", ".tsx"]);
	if (!files.length) skip("No plugin TypeScript found");
	const specs = bareSpecifiers(files);
	if (files.some((file) => file.endsWith(".tsx"))) specs.push("react/jsx-runtime");
	const paths = pathsMap(nodeModules, [...new Set(specs)]);
	const { status, output } = runTsc({
		files,
		paths,
		typeRoots: [path.join(nodeModules, "@types")],
		compilerOptions: {
			strict: true,
			// The pre-existing code is loose about callback params; the baseline
			// captures its real errors without burying them under implicit-any noise.
			noImplicitAny: false,
			module: "ESNext",
			moduleResolution: "Bundler",
			jsx: "react-jsx",
		},
		// What Pi Roam's own tsconfig.plugin.json adds: web facet stylesheet and
		// asset imports (its src/api/v1/web/css.d.ts).
		shims: [
			'declare module "*.module.css" { const classes: Readonly<Record<string, string>>; export default classes; }\ndeclare module "*.css";\ndeclare module "*?url" { const url: string; export default url; }\n',
		],
	});
	const { counts, samples } = parseErrors(output);
	const total = [...counts.values()].reduce((sum, n) => sum + n, 0);
	if (listErrors) {
		for (const key of [...counts.keys()].sort()) console.log(`  - ${key}\n      ${samples.get(key)}`);
	}
	if (status !== 0 && total === 0) {
		fail(`plugin typecheck failed without parseable diagnostics (${files.length} files)`, output);
	}
	if (updateBaseline) {
		writeBaseline(counts);
		console.log(`  ✅ Updated plugin baseline: ${total} error(s) across ${counts.size} signature(s)`);
		return;
	}
	const baseline = readBaseline();
	const regressions = [];
	const improvements = [];
	for (const [key, count] of counts) {
		const allowed = baseline.get(key) ?? 0;
		if (count > allowed) regressions.push({ key, count, allowed });
	}
	for (const [key, allowed] of baseline) {
		const count = counts.get(key) ?? 0;
		if (count < allowed) improvements.push({ key, count, allowed });
	}
	if (regressions.length) {
		const lines = regressions.map(({ key, count, allowed }) => `${key} (found ${count}, baseline ${allowed})\n  ${samples.get(key) ?? ""}`);
		fail(
			`plugin typecheck regressed: ${regressions.length} new/changed error signature(s) (baseline ${baseline.size} signatures, ${total} errors)`,
			lines.join("\n"),
		);
	}
	if (improvements.length) {
		const fixed = improvements.reduce((sum, item) => sum + (item.allowed - item.count), 0);
		console.log(`  ✅ Plugins typecheck clean against baseline (${total} known errors; ${fixed} fixed since baseline — run --update-baseline to lock in)`);
	} else {
		console.log(`  ✅ Plugins typecheck clean against baseline (${total} known errors across ${files.length} files)`);
	}
}

const args = process.argv.slice(2);
const target = args.find((arg) => arg === "extensions" || arg === "plugins");
if (!target) fail("usage: typecheck-ts.mjs <extensions|plugins> [--update-baseline]");
if (!haveTsc()) skip("tsc not installed (use nix develop .#ci, or add typescript to PATH)");
if (target === "extensions") checkExtensions();
else checkPlugins(args.includes("--update-baseline"), args.includes("--list"));
