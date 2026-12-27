import { obj } from "@earendil-works/pi-roam/v1";
import { ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { blendedPlugin } from "./plugin.ts";
import { loadPools, poolKindShort, type PoolConfig } from "./config.ts";

export const BLENDED_POOLS: readonly PoolConfig[] = loadPools();

export const POOL_KINDS = BLENDED_POOLS.map((pool: PoolConfig) => {
	const typeId = `blended-${poolKindShort(pool)}` as ProviderTypeId;
	const Kind = blendedPlugin.thing(`pool-${poolKindShort(pool)}`, {
		implements: ModelProvider,
		version: 1,
		seed: { name: pool.name, input: {} },
		input: obj({}),
		ticks: {},
	});
	return { pool, typeId, Kind };
});

export type PoolKind = (typeof POOL_KINDS)[number];
