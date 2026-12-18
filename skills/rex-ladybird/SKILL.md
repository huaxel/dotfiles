---
name: rex-ladybird
description: Drive the Ladybird browser that runs inside a rex pane from an agent — open pages, read or click a live page through ladyctl. Use when the user names Ladybird, rex-ladybird, or ladyctl; for general in-terminal browsing prefer terminal-browser.
disable-model-invocation: true
---

# Ladybird in a rex pane

Ladybird runs as `--headless=terminal` in a Rex pane. Rex decides where a page opens; each pane exposes DevTools on `127.0.0.1:9317` and up, which `ladyctl` speaks. The Rex module lives at `~/.config/rex/rex-ladybird`. Human keybindings are in [keys](references/keys.md); every `ladyctl` subcommand, module action, and state file is in [commands](references/commands.md).

## Open and read

```bash
rex do ladybird_open url=https://example.org --json   # load in the existing pane
rex do ladybird_new  url=https://example.org --json   # a second browser, own port
ladyctl ls                                            # panes: block, port, address, title
ladyctl -b <block|id suffix|address part> url         # target one pane
ladyctl title | url | --json links
ladyctl eval 'document.querySelector("h1").textContent'
ladyctl open URL | back | forward | reload
```

- **Always pass `url=` to a `rex do` action.** Without it the action opens a picker and waits for a human.
- **You cannot see the page.** `rex capture` returns nothing useful because the page is drawn as graphics. Read it through `snapshot`, `eval`, `links`, and `title`.
- **Confirm which browser you are talking to** (`ladyctl url`) before trusting a result. Without `-b`, `ladyctl` drives the newest pane, and a failed DevTools port bind is silent, so two panes can answer as one.
- `eval` runs in the page's main world, awaits promises, and accepts an expression or a function body. It does not survive navigation. A script that won't parse exits 1 with `no evaluation result`.

## Operate a page

```bash
ladyctl snapshot --list                            # e1<TAB>text<TAB>Search … e4<TAB>button<TAB>Go
ladyctl click e4
ladyctl type e1 'query' --clear --submit
ladyctl press tab enter
ladyctl wait --text Saved --timeout 10
```

Refs belong to one snapshot of one document. After a reload, navigation, or re-render they fail with `no element eN`, and that is deliberate: take a new snapshot. If `type` refuses, click the field first.

`ladyctl: connection refused` means no browser is on that port: check `~/.local/state/rex-ladybird/tabs` or open a pane. `unknown command: chrome` in the pane is harmless on a build without the status-line patch.
