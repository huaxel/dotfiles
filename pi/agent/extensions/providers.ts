/**
 * Bundled provider extensions: Fireworks (Nexus), Tarka, RouterPlus and OpenDesign usage.
 *
 * Pi auto-discovers every top-level .ts file in this directory as its own
 * extension. Keeping these modules behind one entry point loads them as a
 * single extension and lets the two usage bars share their footer-patching
 * helpers. The modules live in ./providers/ (without an index.ts) so Pi does
 * not load them a second time.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import fireworksProvider from "./providers/fireworks.ts";
import opendesignProvider from "./providers/opendesign/index.ts";
import opendesignUsage from "./providers/opendesign-usage.ts";
import routerplusProvider from "./providers/routerplus.ts";
import routerplusUsage from "./providers/routerplus-usage.ts";
import tarkaProvider from "./providers/tarka.ts";

export default async function providers(pi: ExtensionAPI): Promise<void> {
  fireworksProvider(pi);
  tarkaProvider(pi);
  routerplusProvider(pi);
  await opendesignProvider(pi);
  await routerplusUsage(pi);
  await opendesignUsage(pi);
}
