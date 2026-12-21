import { contribute, defineFacet } from "@earendil-works/pi-roam/v1";
import { Http } from "@earendil-works/pi-roam/v1/server";

export default defineFacet((host) =>
	contribute(host, "tailnet-host.http", (self) =>
		self.contribute(Http, { hosts: ["framearch-juan.bonobo-fort.ts.net:9443", "piroam.home", "piroam.home:9443"] }),
	),
);
