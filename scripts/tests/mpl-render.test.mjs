// Golden render tests for the graphs plugin's mpl engine. The renderer has no
// other tests, so this pins one small chart end to end: canvas geometry, PNG
// bytes of both encoders, palette size, and the SVG text content.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { test } from "node:test";

import {
	registerColormapRgba,
	registerColormaps,
	registerFonts,
	registerSidecar,
	subplots,
} from "../../config/pi/plugins/graphs/lib/mpl/index.js";
import { sidecar } from "../../config/pi/plugins/graphs/lib/mpl/annotate.js";
import { allColormaps } from "../../config/pi/plugins/graphs/lib/mpl/colormaps/all.js";
import { allColormapRgba } from "../../config/pi/plugins/graphs/lib/mpl/colormaps/all.rgba.js";
import { allFonts } from "../../config/pi/plugins/graphs/lib/mpl/fonts/all.js";

registerFonts(...allFonts);
registerSidecar(sidecar);
registerColormaps(...allColormaps);
registerColormapRgba(...allColormapRgba);

const sha256 = (data) => createHash("sha256").update(data).digest("hex");

function goldenChart() {
	const [fig, ax] = subplots({ figsize: [4, 3], dpi: 100 });
	ax.plot([0, 1, 2, 3], [0, 1, 4, 9], "o-", { label: "squares" });
	ax.set_title("golden");
	ax.set_xlabel("x");
	ax.set_ylabel("y");
	ax.legend();
	ax.grid(true);
	return fig;
}

// Bump these only for an intentional renderer/layout change, and say so in the
// commit message: they are the regression alarm for the whole engine.
const PNG_SHA256 = "43d17373b19356629b8ad6cd9a988f1b92128a3972131f1cf672399f58c5ade3";
const PNG_BYTES = 14490;
const PALETTE_SHA256 = "41c9618b3fb7f3464456d3f4656f4f2b4a6cd77ef55ef8625055684ec689f532";
const PALETTE_BYTES = 4905;

test("PNG rendering is deterministic and matches the golden chart", () => {
	const fig = goldenChart();
	const first = fig.toPNGSync();
	const second = fig.toPNGSync();
	assert.deepEqual(Buffer.from(first), Buffer.from(second), "repeated render differs");
	assert.equal(first.length, PNG_BYTES);
	assert.equal(sha256(first), PNG_SHA256);
	// PNG signature and IHDR geometry (400x300 at 4x3 inches, 100 dpi).
	const png = Buffer.from(first);
	assert.deepEqual([...png.subarray(0, 8)], [137, 80, 78, 71, 13, 10, 26, 10]);
	assert.equal(png.subarray(12, 16).toString("latin1"), "IHDR");
	assert.equal(png.readUInt32BE(16), 400);
	assert.equal(png.readUInt32BE(20), 300);
});

test("indexed palette output shrinks the file and stays byte-stable", () => {
	const fig = goldenChart();
	const full = fig.toPNGSync();
	const palette = fig.toPNGSync({ colors: 64 });
	assert.ok(palette.length < full.length / 2, "palette output should be much smaller");
	assert.equal(palette.length, PALETTE_BYTES);
	assert.equal(sha256(palette), PALETTE_SHA256);
	assert.deepEqual(Buffer.from(palette), Buffer.from(fig.toPNGSync({ colors: 64 })));
});

test("SVG output carries the chart text and contains no non-finite coordinates", () => {
	const fig = goldenChart();
	const svg = fig.toSVG();
	assert.match(svg, /<svg\b/);
	assert.match(svg, /golden/);
	assert.match(svg, /squares/);
	assert.doesNotMatch(svg, /\bNaN\b|\bInfinity\b/);
	assert.equal(svg, fig.toSVG());
});
