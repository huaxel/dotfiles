import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { defineExtension, section } from "@earendil-works/pi-roam/v1/worker";
import { HarnessPlugins } from "@earendil-works/pi-roam/v1/worker/harness";
import { appendSystemPlugin } from "./plugin.ts";

function agentDir(): string {
	return process.env.PI_CODING_AGENT_DIR?.trim() || path.join(os.homedir(), ".pi", "agent");
}

export function appendSystemText(): string | undefined {
	try {
		const text = fs.readFileSync(path.join(agentDir(), "APPEND_SYSTEM.md"), "utf8").trim();
		return text.length > 0 ? text : undefined;
	} catch {
		return undefined;
	}
}

export default defineFacet((host) => {
	contribute(host, appendSystemPlugin.id("worker"), (part) => {
		part.contribute(HarnessPlugins, [
			defineExtension({
				name: appendSystemPlugin.id("agent"),
				sections: [section("append-system", () => appendSystemText())],
			}),
		]);
	});
});
