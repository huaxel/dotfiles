import { obj } from "@earendil-works/pi-roam/v1";
import { ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { loadLlamaServers, type LlamaServer } from "./config.ts";
import { llamaServersPlugin } from "./plugin.ts";

export const LLAMA_SERVERS: readonly LlamaServer[] = loadLlamaServers();

export interface LlamaKind {
	readonly server: LlamaServer;
	readonly typeId: ProviderTypeId;
	readonly Kind: ReturnType<typeof llamaServersPlugin.thing>;
}

export const LLAMA_KINDS: readonly LlamaKind[] = LLAMA_SERVERS.map((server) => {
	const typeId = `llama-${server.id}` as ProviderTypeId;
	const Kind = llamaServersPlugin.thing(`server-${server.id}`, {
		implements: ModelProvider,
		version: 1,
		seed: { name: server.name, input: {} },
		input: obj({}),
		ticks: {},
	});
	return { server, typeId, Kind };
});
