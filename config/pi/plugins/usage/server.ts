import { allow, constant, defineFacet, deny } from "@earendil-works/pi-roam/v1";
import { UsageObject } from "./contract.ts";
import { collectUsageRows } from "./lib/snapshot.ts";

const NOT_PERSON = deny("usage: provider usage is for signed-in people");

export default defineFacet((host) => {
	host.serve(
		UsageObject,
		(_params, self) => ({
			snapshots: constant([]),
			snapshot: ({ refresh }) => collectUsageRows(refresh === true),
		}),
		{
			admit: (_params, principal) =>
				constant(principal.kind === "person" ? allow({}) : NOT_PERSON),
		},
	);
});
