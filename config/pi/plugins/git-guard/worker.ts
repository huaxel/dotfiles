import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { defineExtension, hook, ToolTask } from "@earendil-works/pi-roam/v1/worker";
import { HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { gitGuardPlugin } from "./plugin.ts";

export const GIT_ENV_PREFIX =
	"export GIT_EDITOR=true GIT_SEQUENCE_EDITOR=true GIT_MERGE_AUTOEDIT=no\n";
export const NO_VERIFY_RE = /\bgit\b[^;\n]*\bcommit\b[^;\n]*(?:--no-verify\b|(?:^|\s)-n(?=\s|$))/;
export const GIT_COMMAND_RE = /(?:^|[;&|]|\n)\s*git(?:\s|$)/;
export const BLOCK_REASON =
	"BLOCKED: --no-verify is not allowed. Git hooks exist for a reason. " +
	"Do not attempt to bypass them. Instead: fix the underlying issue that " +
	"is causing the hook to fail, or ask the user for help.";

export function isGitCommand(command: string): boolean {
	return GIT_COMMAND_RE.test(command);
}

export function interceptGitCommand(command: string): { command: string; block: boolean; reason?: string } {
	if (!isGitCommand(command)) return { command, block: false };
	if (NO_VERIFY_RE.test(command)) return { command, block: true, reason: BLOCK_REASON };
	return { command: `${GIT_ENV_PREFIX}${command}`, block: false };
}

export default defineFacet((host) => {
	contribute(host, gitGuardPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: gitGuardPlugin.id("agent"),
				hooks: [
					hook(ToolTask, {
						beforeTool: (call) => {
							if (call.name !== "bash") return undefined;
							const command = (call.arguments as { command?: unknown }).command;
							if (typeof command !== "string") return undefined;
							const interception = interceptGitCommand(command);
							if (interception.block) return { block: interception.reason ?? BLOCK_REASON };
							if (interception.command !== command) {
								return { arguments: { ...call.arguments, command: interception.command } };
							}
							return undefined;
						},
					}),
				],
			}),
		]);
	});
});
