import { defineFacet, Translations } from "@earendil-works/pi-roam/v1";
import { appView, MonitoringIcon } from "@earendil-works/pi-roam/v1/web";
import { composerPart } from "@earendil-works/pi-roam/v1/web/transcript";
import { UsageApp } from "./contract.ts";
import { messages } from "./messages.ts";
import { UsageScreen } from "./usage-app.tsx";
import { UsageFooterPart } from "./usage-footer.tsx";
import { usagePlugin } from "./plugin.ts";

export default defineFacet((_host, self) => {
	appView(self, {
		id: UsageApp,
		title: messages.message("appTitle"),
		icon: MonitoringIcon,
		component: UsageScreen,
	});
	composerPart(self, { slot: "footer", part: usagePlugin.id("provider-usage"), component: UsageFooterPart });
	self.contribute(Translations, messages.translations);
});
