import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { thingHarness, SessionSettings } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { VibeProviderKind } from "./contract.ts";
import { vibePlugin } from "./plugin.ts";
import { createVibeRuntime } from "./lib/provider.ts";
import { VibeSessionPool } from "./lib/provider-session.ts";

export default defineFacet((host, self) => {
	thingHarness(self, VibeProviderKind);
	contribute(host, vibePlugin.id("provider"), (part) => {
		const settings = part.registry(SessionSettings);
		const getCwd = () => {
			const s = settings.value;
			if (s && s.known) {
				const own = s.conversations.get(s.main)?.location;
				const location = own === undefined ? s.location : own;
				if (location?.folder) return location.folder;
			}
			return process.cwd();
		};
		const pool = new VibeSessionPool({});
		const runtime = createVibeRuntime({
			pool,
			getCwd,
			getSessionId: () => undefined,
			getSettings: () => ({}),
		});
		(globalThis as Record<symbol, unknown>)[Symbol.for("local.vibe.provider")] = runtime.provider;
		part.contribute(ModelProviderCode, [{ kind: VibeProviderKind.name, load: async () => runtime.provider }]);
	});
});
