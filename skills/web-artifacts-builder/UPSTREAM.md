# Source and adaptation

Promoted from the pinned vendor catalog copy at `skills/synced/c52af476-7246-4b53-919e-ec158c2e1ad9_737f3636-ca9d-402c-b405-9a1c3436b285/web-artifacts-builder` (Dotfiles commit `8a15e103894550c1e26e1d23953b323cf37360a6`).

- Upstream: Anthropic example skills (`web-artifacts-builder`), Apache License 2.0. The original `LICENSE.txt` and `scripts/shadcn-components.tar.gz` are retained unchanged.
- Local changes:
  - Skill text: explicit-only invocation, commands qualified from the skill directory, positive design rules, browser-pane delivery.
  - `init-artifact.sh`: fails on missing Node/pnpm instead of installing pnpm globally, refuses an existing project directory, fixes macOS `sed -i`, drops `baseUrl` (removed in TypeScript 7), requires Node 20+ (drops the Vite 5 / Node 18 branch), pins `create-vite@9.4.1` and every installed package to its verified major (notably `react-day-picker@^9` and `react-resizable-panels@^2` for the bundled components), adds `vite-plugin-singlefile`, and marks the default tokens as placeholders.
  - `bundle-artifact.sh`: rewritten to typecheck and build with Vite single-file. The upstream Parcel + html-inline path failed on a fresh 2026-12-16 scaffold (`Undefined dialect json specified`).
- Hydration excludes the pinned vendor copy via `LOCAL_OVERRIDES` in `scripts/skill_bundle.py`, so this top-level copy is canonical.
- Verified 2026-12-16: fresh init, `tsc -b`, and bundle of an app using calendar, resizable, card, and dialog; headless Chromium rendered all of them from a `file://` URL. Other components were typechecked, not rendered.

This is a locally maintained adaptation, not an automatically synchronized upstream copy.
