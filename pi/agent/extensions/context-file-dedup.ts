import { realpathSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Our shared AGENTS.md is reachable through both Pi's global agent directory
// and the project. Pi 1.7 deduplicates by path spelling, not physical file.
export default function contextFileDedup(pi: ExtensionAPI) {
  pi.on("before_agent_start", (event) => {
    const options = event.systemPromptOptions;
    if (!options?.contextFiles || options.contextFiles.length < 2) return;

    const seen = new Map<string, Set<string>>();
    const unique = options.contextFiles.filter(({ path, content }) => {
      let physicalPath: string;
      try {
        physicalPath = realpathSync(path);
      } catch {
        // Preserve loaded instructions when the original path is unavailable.
        return true;
      }
      let snapshots = seen.get(physicalPath);
      if (!snapshots) seen.set(physicalPath, snapshots = new Set());
      if (snapshots.has(content)) return false;
      snapshots.add(content);
      return true;
    });
    if (unique.length !== options.contextFiles.length) options.contextFiles = unique;
  });
}
