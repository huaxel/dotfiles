import { obj } from "@earendil-works/pi-roam/v1";
import { ModelProvider, type ProviderTypeId } from "@earendil-works/pi-roam/v1/providers";
import { opendesignPlugin } from "./plugin.ts";

export const OPENDESIGN_TYPE = "opendesign" as ProviderTypeId;

export const OpendesignProviderKind = opendesignPlugin.thing("provider", {
	implements: ModelProvider,
	version: 1,
	seed: { name: "OpenDesign", input: {} },
	input: obj({}),
	ticks: {},
});
