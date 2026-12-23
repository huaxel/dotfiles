import {
	arr,
	bool,
	method,
	num,
	nul,
	obj,
	opt,
	Server,
	type Static,
	str,
	union,
} from "@earendil-works/pi-roam/v1";
import { usagePlugin } from "./plugin.ts";

export const UsageApp = usagePlugin.app("app");

export const UsageWindowRow = obj({
	label: str(),
	usedPercent: num(),
	resetsIn: opt(str()),
	resetsAt: opt(union([str(), nul()])),
	resetDescription: opt(union([str(), nul()])),
});
export type UsageWindowRow = Static<typeof UsageWindowRow>;

export const UsageProviderRow = obj({
	provider: str(),
	label: str(),
	windows: arr(UsageWindowRow),
	error: opt(str()),
	fetchedAt: opt(num()),
});
export type UsageProviderRow = Static<typeof UsageProviderRow>;

export const UsageRows = arr(UsageProviderRow);

export const UsageObject = usagePlugin.remote("snapshot", {
	version: 1,
	params: {},
	hostAddress: () => Server(),
	admission: obj({}),
	state: { snapshots: UsageRows },
	methods: {
		snapshot: method(obj({ refresh: opt(bool()) }), UsageRows),
	},
});
