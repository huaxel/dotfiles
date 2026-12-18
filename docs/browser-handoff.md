# Interactive browser handoff in Rex

Use an available backend on the intended host and load its `terminal-browser` skill. Honor a browser named by the user. Ladybird in a Rex pane has no skill: the module is `~/projects/rex-extensions/extensions/rex-ladybird` and its CLI is `ladyctl`. Plain document fetches and tests that specifically require a headless browser don't need a Rex pane.

## Headless Linux

If `terminal-browser` cannot start without a display and `xvfb-run` is installed on the Rex host, launch it **inside the Rex pane**:

```sh
xvfb-run -n <unused-display-number> -s '-screen 0 1280x800x24 -nolisten tcp' terminal-browser open <url>
```

Replace both placeholders before running. For display `N`, check that `/tmp/.XN-lock` and `/tmp/.X11-unix/XN` are absent before selecting it. Leave X authentication enabled.

Verify that the browser is in the intended pane and that you can read the page, then leave it available for the user to take over. If neither backend is usable, say so and use a suitable fallback.
