---
name: web-artifacts-builder
description: Build complex, multi-component HTML artifacts with React, TypeScript, Vite, Tailwind CSS and shadcn/ui, bundled into a single self-contained bundle.html. Use for stateful, interactive, routed or shadcn/ui frontends rather than simple single-file HTML/JSX pages. Initializes a fresh project, extracts 40+ components, and bundles with Vite and vite-plugin-singlefile.
license: Complete terms in LICENSE.txt
disable-model-invocation: true
---

# Web Artifacts Builder

Build an elaborate frontend and ship it as one self-contained HTML file.

Paths to `scripts/` below are relative to this skill's directory (the directory containing this `SKILL.md`). Set `SKILL_DIR` to that absolute path before running the scripts; for a shared install this is usually `~/.agents/skills/web-artifacts-builder`.

## Quick Start

### Step 1: Initialize Project

```bash
bash "$SKILL_DIR/scripts/init-artifact.sh" <project-name>
cd <project-name>
```

The initialization script requires Node 20.19+ and `pnpm`. It creates a configured Vite + React + TypeScript project with:

- Tailwind CSS 3.4.1 using the shadcn/ui CSS-variable theme
- `@/` path aliases in the TypeScript and Vite configs
- 40+ shadcn/ui components, Radix UI primitives, `cn` helper, and toast hook unpacked into `src/`
- `vite-plugin-singlefile`, so `pnpm dev` and the final bundle use the same Vite pipeline

Versions are pinned to majors verified on 2026-12-16: `create-vite@9.4.1` (which fixes React 19, Vite 8, and TypeScript 7) and every package the script installs. The bundled `calendar` and `resizable` components break on `react-day-picker` 10 and `react-resizable-panels` 4, which is why upgrades are deliberate: bump a pin in `init-artifact.sh`, then rerun init and bundle on a probe app.

### Step 2: Develop the Artifact

Edit the generated project. A few conventions to keep in mind:

- Import UI components from `@/components/ui/<component>` (for example `@/components/ui/button` or `@/components/ui/card`).
- Import `cn` from `@/lib/utils`. Components live in `src/components/ui/`, utility code in `src/lib/`, and hooks in `src/hooks/`.
- Before building UI, replace the placeholder shadcn neutral tokens and `--radius` in `src/index.css` with your chosen palette, and set fonts in `tailwind.config.js`.
- Keep the application self-contained so it still works when bundled into one HTML file. Avoid external runtime asset dependencies unless they are intentional and reachable.
- Add or update tests only when the task calls for them; do not delay presenting the artifact to run them upfront.

### Step 3: Bundle to Single HTML File

From the project root (the directory containing `package.json` and `index.html`):

```bash
bash "$SKILL_DIR/scripts/bundle-artifact.sh"
```

This writes `bundle.html`, a self-contained artifact with JavaScript, CSS, and imported assets inlined. The script:

- Typechecks with `tsc -b`, so type errors fail the bundle
- Builds with Vite; `vite-plugin-singlefile` inlines every chunk and asset
- Copies `dist/index.html` to `bundle.html` and fails if any external `assets/` reference remains

It installs nothing and needs no network. Files in `public/` are not inlined: import assets from `src/` instead, or embed them.

### Step 4: Deliver the Artifact

Share the resulting `bundle.html` with the user. In a terminal environment, open it in a browser pane (for example with the `terminal-browser` skill: `terminal-browser open bundle.html`), or provide the file path and a short summary of what it does. The single HTML file is the deliverable.

### Step 5: Test or Visualize the Artifact (Optional)

Only do this if the user asks or a concrete issue needs checking. Use available browser tooling (such as the `terminal-browser` skill, Playwright, or Puppeteer) to open and exercise `bundle.html`. Avoid testing every artifact upfront; it adds latency before the user can see the result.

## Design & Style Guidelines

Decide the visual direction before writing components:

1. Pick a font pairing (display plus text) and load or embed it, or deliberately use a system stack. Not Inter by default.
2. Pick one dominant color and one accent, and write them into the tokens in `src/index.css`.
3. Vary corner radius by role (sharp for data surfaces, softer for controls) instead of one radius everywhere.
4. Let the content set the layout: left-aligned reading flow, grids for data, and centering only for genuinely singular content.

Avoid what reads as generic "AI slop": excessive centered layouts, purple gradients, uniform rounded corners, and Inter. Check contrast and focus and hover states so the result works as an interface, not just a screenshot.

## Reference

- shadcn/ui components: https://ui.shadcn.com/docs/components
