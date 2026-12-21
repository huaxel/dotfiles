import { contribute, defineFacet, type Provider } from "@earendil-works/pi-roam/v1";
import {
	createAssistantMessageEventStream,
	getCurrentSystemPrompt,
	getCurrentTools,
} from "@earendil-works/pi-roam/v1/worker";
import { thingHarness, SessionSettings } from "@earendil-works/pi-roam/v1/worker/harness";
import { ModelProviderCode } from "@earendil-works/pi-roam/v1/worker/providers";
import { AGY_ENTRIES, AntigravityProviderKind } from "./contract.ts";
import { antigravityPlugin } from "./plugin.ts";
import { createAgyStreamSimple } from "./lib/provider.ts";
import { toProviderModelDef } from "./lib/provider-models.ts";

function makeProvider(getDir: () => string): Provider {
	const entries = AGY_ENTRIES.map((entry) => ({ ...entry, efforts: [...entry.efforts] }));
	let dir = getDir();
	const streamSimple = createAgyStreamSimple(
		{
			createStream: () => {
				const real = createAssistantMessageEventStream();
				const push = real.push.bind(real);
				return Object.assign(real, {
					push: (event: Record<string, unknown>) => push(event as never),
				});
			},
			getSystemPrompt: (messages) => getCurrentSystemPrompt(messages as never),
		},
		{ entries, get dir() { return getDir(); } } as never,
	);
	const models = entries.map((entry) => ({
		...toProviderModelDef(entry),
		api: "agy-provider",
		provider: "antigravity",
		baseUrl: "agy-provider://antigravity",
	}));
	const stream = (model: any, context: any, options: any) => {
		const dirNow = getDir();
		void dir;
		return streamSimple(
			{ id: model.id },
			context.messages,
			{ signal: options?.signal, reasoning: options?.reasoning, tools: getCurrentTools(context.messages) },
		) as any;
	};
	return {
		id: "antigravity",
		name: "Antigravity (agy)",
		baseUrl: "agy-provider://antigravity",
		auth: {
			apiKey: {
				name: "Antigravity CLI",
				resolve: async () => ({ auth: { apiKey: "not-used" }, source: "Antigravity CLI" }),
			},
		},
		getModels: () => models as never,
		stream,
		streamSimple: stream,
	} as Provider;
}

export default defineFacet((host, self) => {
	thingHarness(self, AntigravityProviderKind);
	contribute(host, antigravityPlugin.id("provider"), (part) => {
		const settings = part.registry(SessionSettings);
		const getDir = () => {
			const s = settings.value;
			if (s && s.known) {
				const own = s.conversations.get(s.main)?.location;
				const location = own === undefined ? s.location : own;
				if (location?.folder) return location.folder;
			}
			return process.cwd();
		};
		const provider = makeProvider(getDir);
		part.contribute(ModelProviderCode, [{ kind: AntigravityProviderKind.name, load: async () => provider }]);
	});
});
