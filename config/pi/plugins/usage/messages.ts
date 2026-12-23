import { usagePlugin } from "./plugin.ts";

export const messages = usagePlugin.messages({
	en: {
		appTitle: "Usage",
		title: "Provider usage",
		refresh: "Refresh",
		loading: "Loading provider usage…",
		noWindows: "No usage windows reported.",
		failed: "Could not load provider usage.",
		resetsIn: (value: string) => `resets in ${value}`,
		resetsAt: (value: string) => `resets ${value}`,
		used: (percent: number) => `${Math.round(percent)}% used`,
		providerError: "Unavailable",
	},
});
