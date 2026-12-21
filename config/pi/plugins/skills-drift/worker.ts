import { lstatSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { defineExtension, section } from "@earendil-works/pi-roam/v1/worker";
import { HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { skillsDriftPlugin } from "./plugin.ts";

export const DEFAULT_SHARED_ROOT = join(homedir(), ".agents", "skills");

export function straySkillEntries(sharedRoot: string = DEFAULT_SHARED_ROOT): string[] {
	let entries: string[];
	try {
		entries = readdirSync(sharedRoot);
	} catch {
		return [];
	}
	return entries
		.filter((name) => !name.startsWith("."))
		.filter((name) => {
			try {
				return !lstatSync(join(sharedRoot, name)).isSymbolicLink();
			} catch {
				return false;
			}
		})
		.sort();
}

export function strayNotice(strays: readonly string[]): string {
	const shown = strays.slice(0, 6).join(", ") + (strays.length > 6 ? ", …" : "");
	return (
		`Skills installed into ~/.agents/skills (${strays.length}): ${shown}. ` +
		"The catalog only links skills there, so a harness installed these. " +
		"They are outside Git; delete them unless you meant to keep one."
	);
}

export default defineFacet((host) => {
	contribute(host, skillsDriftPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: skillsDriftPlugin.id("agent"),
				sections: [
					section("skills-drift", () => {
						const strays = straySkillEntries();
						if (strays.length === 0) return undefined;
						return `## Skills drift\n\n${strayNotice(strays)}`;
					}),
				],
			}),
		]);
	});
});
