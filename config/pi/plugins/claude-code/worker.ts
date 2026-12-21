import { defineFacet } from "@earendil-works/pi-roam/v1";
import { thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { createClaudeCodeProvider } from "./lib/provider.ts";
import { ClaudeCodeProviderKind } from "./contract.ts";

export default defineFacet((_host, self) => {
	thingHarness(self, ClaudeCodeProviderKind);
	self.contribute(ModelProviderCode, [
		{ kind: ClaudeCodeProviderKind.name, load: async () => createClaudeCodeProvider() },
	]);
});
