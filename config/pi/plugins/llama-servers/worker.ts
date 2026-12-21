import type { Api, Provider } from "@earendil-works/pi-roam/v1";
import { defineFacet } from "@earendil-works/pi-roam/v1";
import { thingHarness } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { openAICompletionsApi } from "@earendil-works/pi-roam/v1/worker";
import { LLAMA_KINDS, type LlamaKind } from "./contract.ts";

function routerProvider(kind: LlamaKind): Provider {
	const streams = openAICompletionsApi();
	return {
		id: kind.typeId,
		name: kind.server.name,
		auth: { apiKey: { name: `${kind.server.name} (llama.cpp router)`, resolve: async () => undefined } },
		chatApis: ["openai-completions"] as Api[],
		getModels: () => [],
		stream: (model, context, options) => streams.stream(model, context, options),
		streamSimple: (model, context, options) => streams.streamSimple(model, context, options),
	};
}

export default defineFacet((_host, self) => {
	for (const kind of LLAMA_KINDS) {
		thingHarness(self, kind.Kind);
	}
	self.contribute(
		ModelProviderCode,
		LLAMA_KINDS.map((kind) => ({
			kind: kind.Kind.name,
			load: async () => routerProvider(kind),
		})),
	);
});
