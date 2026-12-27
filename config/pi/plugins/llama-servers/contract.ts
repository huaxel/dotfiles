import { obj } from "@earendil-works/pi-roam/v1";
import { ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { loadLlamaServers, type LlamaServer } from "./config.ts";
import { llamaServersPlugin } from "./plugin.ts";

export const LLAMA_SERVERS: readonly LlamaServer[] = loadLlamaServers();

export const LLAMA_KINDS = LLAMA_SERVERS.map((server: LlamaServer) => {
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

export type LlamaKind = (typeof LLAMA_KINDS)[number];
