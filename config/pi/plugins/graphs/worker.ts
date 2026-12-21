import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { resolve, join } from "node:path";
import { arr, bool, contribute, defineFacet, int, obj, oneOf, opt, str, unknown } from "@earendil-works/pi-roam/v1";
import { defineExtension } from "@earendil-works/pi-roam/v1/worker";
import { defineTool, HarnessPlugins, SessionSettings } from "@earendil-works/pi-roam/v1/worker/harness";
import { graphsPlugin } from "./plugin.ts";
import { renderChart, MPL_DEFAULT_THEME, resolveRc, resolveThemeStyle, type MplRenderInput } from "./lib/render.ts";
import { expandDataRefs } from "./lib/data.ts";
import { renderAnsiChart } from "./lib/ansi.ts";

function withSavedSpec(params: Record<string, unknown>): MplRenderInput {
	const { from, ...overrides } = params;
	if (!from) {
		if (!params.calls) throw new Error("calls is required unless from points at a saved spec");
		return params as unknown as MplRenderInput;
	}
	const path = String(from) === "~" || String(from).startsWith("~/") ? join(homedir(), String(from).slice(2)) : resolve(String(from));
	let saved: Record<string, unknown>;
	try {
		saved = JSON.parse(readFileSync(path, "utf8")) as Record<string, unknown>;
	} catch (error) {
		throw new Error(`from: cannot read ${path}: ${error instanceof Error ? error.message : String(error)}`);
	}
	const { renderedAt: _renderedAt, from: _from, ...spec } = saved;
	const defined = Object.fromEntries(Object.entries(overrides).filter(([, value]) => value !== undefined));
	const merged = { ...spec, ...defined } as unknown as MplRenderInput;
	if (!Array.isArray(merged.calls)) throw new Error(`from: ${path} has no calls`);
	return merged;
}

const MPL_HELP =
	"Spec: { calls, theme?, rc?, grid?, format?, scale?, name?, tight_layout?, palette?, interactive?, cols?, from? }. " +
	'calls: [[method, [positional args], {kwargs}], ...] applied in order, e.g. ["plot", [x, y, "o-"], {label: "a"}]. ' +
	'grid: {rows, cols, sharex?, sharey?, width_ratios?, height_ratios?}; use ["sca", [i]] to select an Axes. ' +
	'format: "png" (default), "svg", "both", "html", or "ansi". scale: 0.25-4 (default 2). ' +
	'Data refs: {"$csv": "path", "x": "col", "y": "col"}, {"$csv": "path", "column": "col"}, {"$json": "path"}; relative paths use the session folder. ' +
	'Dates: {"$dates": [...]}, {"$date": "..."}; ticks: ["$concise_x", []], ["$date_x", ["MonthLocator", {interval: 1}, "%b %d" | "concise"]]. ' +
	'Theme defaults to catppuccin-macchiato; rc overrides matplotlib keys (e.g. {"figure.figsize": [9, 4]}). ' +
	'Charts are written under ~/.pi/agent/work/charts/<date>/; identical specs reuse files. Use from to reload a saved spec JSON.';

function mplRenderTool(getSessionFolder: () => string | undefined) {
	return defineTool({
		name: "mpl_render",
		direct: true,
		description: `Draw matplotlib-style charts with mpl and return PNG/SVG. ${MPL_HELP}`,
		parameters: obj({
			calls: opt(arr(arr(unknown(), { minItems: 1, maxItems: 3 }), { minItems: 1, maxItems: 250 })),
			theme: opt(str()),
			rc: opt(unknown()),
			grid: opt(unknown()),
			format: opt(oneOf("png", "svg", "both", "html", "ansi")),
			scale: opt(int({ min: 1, max: 4 })),
			name: opt(str()),
			tight_layout: opt(bool()),
			palette: opt(oneOf("theme", "okabe-ito", "tableau")),
			interactive: opt(bool()),
			cols: opt(int({ min: 20, max: 300 })),
			from: opt(str()),
		}),
		execute: async (params, api) => {
			const cwd = getSessionFolder() ?? api.env?.cwd ?? process.cwd();
			const dataOptions = { baseDir: cwd };
			try {
				const input = withSavedSpec(params as Record<string, unknown>);
				if (input.format === "ansi") {
					const spec = expandDataRefs({ calls: input.calls, grid: input.grid, rc: input.rc, theme: input.theme }, dataOptions);
					const chart = renderAnsiChart({
						calls: spec.calls,
						rc: resolveRc(input),
						grid: spec.grid,
						style: resolveThemeStyle(input.theme ?? MPL_DEFAULT_THEME),
						cols: input.cols,
					});
					return { output: [{ type: "text" as const, text: chart.lines.join("\n") }] };
				}
				const out = renderChart(input, undefined, dataOptions);
				const image = out.png
					? { type: "image" as const, data: Buffer.from(out.png).toString("base64"), mimeType: "image/png" as const }
					: undefined;
				const paths = [out.pngPath, out.svgPath, out.htmlPath, out.specPath].filter(Boolean).join("\n");
				return { output: [...(image ? [image] : []), { type: "text" as const, text: paths }] };
			} catch (error) {
				const message = error instanceof Error ? error.message : String(error);
				return { output: [{ type: "text" as const, text: `mpl_render failed: ${message}` }], isError: true };
			}
		},
	});
}

export default defineFacet((host) => {
	contribute(host, graphsPlugin.id("worker"), (part) => {
		const settings = part.registry(SessionSettings);
		const getSessionFolder = () => {
			const s = settings.value;
			if (!s || !s.known) return undefined;
			const own = s.conversations.get(s.main)?.location;
			const location = own === undefined ? s.location : own;
			return location?.folder;
		};
		part.contribute(HarnessPlugins, [
			defineExtension({ name: graphsPlugin.id("agent"), tools: [mplRenderTool(getSessionFolder)] }),
		]);
	});
});
