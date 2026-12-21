import type { Api, Provider } from "@earendil-works/pi-roam/v1";
import { defineFacet } from "@earendil-works/pi-roam/v1";
import { thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { openAICompletionsApi } from "@earendil-works/pi-roam/v1/worker";
import { OPENDESIGN_TYPE, OpendesignProviderKind } from "./contract.ts";

function routerProvider(): Provider {
	const streams = openAICompletionsApi();
	return {
		id: OPENDESIGN_TYPE,
		name: "OpenDesign",
		auth: { apiKey: { name: "OpenDesign (API key)", resolve: async () => undefined } },
		chatApis: ["openai-completions"] as Api[],
		getModels: () => [],
		stream: (model, context, options) => streams.stream(model, context, options),
		streamSimple: (model, context, options) => streams.streamSimple(model, context, options),
	};
}

export default defineFacet((_host, self) => {
	thingHarness(self, OpendesignProviderKind);
	self.contribute(ModelProviderCode, [
		{ kind: OpendesignProviderKind.name, load: async () => routerProvider() },
	]);
});
