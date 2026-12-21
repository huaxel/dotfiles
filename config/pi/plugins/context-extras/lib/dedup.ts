import { realpathSync } from "node:fs";

type MessageLike = {
	readonly role?: string;
	readonly sections?: Readonly<Record<string, string | null>>;
};

const PROJECT_INSTRUCTIONS = /^<project_instructions path="([^"]+)">\n([\s\S]*)\n<\/project_instructions>$/;

/**
 * Remove physically identical AGENTS.md prompt sections reached through different paths, matching the TUI
 * context-file-dedup extension: dedupe by realpath + exact content, keeping the first in prompt order.
 * Pi Roam renders each AGENTS.md file as its own system section patch. This runs before each request and never
 * mutates the stored transcript.
 */
export function dedupProjectInstructions<T extends MessageLike>(messages: readonly T[]): readonly T[] {
	const effective = new Map<string, string>();
	for (const message of messages) {
		if (message.role !== "system" || message.sections === undefined) continue;
		for (const [key, value] of Object.entries(message.sections)) {
			if (value === null) effective.delete(key);
			else effective.set(key, value);
		}
	}

	const seen = new Map<string, Set<string>>();
	const duplicateKeys = new Set<string>();
	for (const [key, value] of effective) {
		if (typeof value !== "string") continue;
		const match = PROJECT_INSTRUCTIONS.exec(value);
		if (match === null) continue;
		const filePath = match[1]!;
		const content = match[2]!;
		let physicalPath: string;
		try {
			physicalPath = realpathSync(filePath);
		} catch {
			// Preserve loaded instructions when the original path is unavailable.
			continue;
		}
		let snapshots = seen.get(physicalPath);
		if (snapshots === undefined) {
			snapshots = new Set<string>();
			seen.set(physicalPath, snapshots);
		}
		if (snapshots.has(content)) duplicateKeys.add(key);
		else snapshots.add(content);
	}

	if (duplicateKeys.size === 0) return messages;
	let changed = false;
	const unique = messages.map((message) => {
		if (message.role !== "system" || message.sections === undefined) return message;
		let removed = false;
		const sections: Record<string, string | null> = {};
		for (const [key, value] of Object.entries(message.sections)) {
			if (duplicateKeys.has(key)) {
				removed = true;
				continue;
			}
			sections[key] = value;
		}
		if (!removed) return message;
		changed = true;
		return { ...message, sections };
	});
	return changed ? unique : messages;
}
