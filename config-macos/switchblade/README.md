# Switchblade (macOS)

Prototype Switchblade configuration ported from the Alfred workflows. Switchblade
is not packaged in nixpkgs and self-updates; install the signed macOS arm64
archive from <https://anoma.ly/switchblade/> into `~/Applications/Switchblade.app`.
Home Manager copies these files into `~/.config/switchblade` (real files, not
store symlinks — Switchblade skips symlinked extension folders).

## What is ported

| Alfred workflow | Switchblade replacement |
| --- | --- |
| App Launchers (`g`, `ch`, `oa`, `ai`) | `extensions/launchers/switchblade.toml` + `helpers/launch-*.sh` |
| Writing Assistant (rewrite actions) | `extensions/writing/switchblade.toml` (OpenCode AI prompts, paste-back) |
| Local Search `ask` | `scripts/ask-docs.sh` Script Command (plain-text answer, copied on finish) |
| Local Search `docs`/`sdoc`/`photos`/`mail` | `scripts/find-*.sh` Script Commands open the top existing hit directly (no result list) |
| Shimmering Obsidian | `scripts/obsidian-search.sh`, `obsidian-daily.sh`, `obsidian-new-note.sh`, `obsidian-open-note.sh`, `obsidian-tag-search.sh` open the matching `obsidian://` URI for the `JBM` vault |
| App Launchers Chrome tabs | Built-in Browser Tabs command (`cmd:tabs`) |
| System Settings Explorer | Built-in Settings search (`settings_pane` rows open the matching pane directly, e.g. `wifi`, `touch id`); browsing the grid stays in Alfred |
| AirPods Connector | Built-in Bluetooth view (`switchblade --mode bluetooth`) |
| Color Picker | Built-in Color Inspector / `oklch(...)` answers |

## What stays in Alfred

- **Local Search result lists**: `find-docs.sh`, `find-sdoc.sh`, `find-photos.sh`,
  and `find-mail.sh` open the first existing hit directly; choosing among the
  other rows still requires Alfred. Switchblade has no script-filter API,
  plugins cannot exec local programs or read files, and `file://` opens are
  blocked.
- **System Settings Explorer grid**: Switchblade's built-in Settings search
  opens the matching pane directly; the Alfred grid stays for browsing.
- **Shimmering Obsidian** remaining commands (bookmarks, recent files, attachments,
  copy-link, vault backup/settings, workspaces): only the vault search, daily note,
  new note, open note, and tag search URI shortcuts are ported.
- **Share with AirDrop** and the Writing Assistant autocorrect/synonym helpers.

## Tips

- Script Commands take their query after you pick the row (`↵` or `⇥` opens
the argument prompt), not inline as `docs <query>`. Use `⌘K → Set Alias` or
`⌘K → Configure Hotkey` on a row to bind short aliases/chords such as `docs`,
`mail`, or `photos`.
- Built-in Settings search opens `settings_pane` rows directly, and built-in
Browser Tabs covers the Alfred Chrome tab switcher.

## Validate

```sh
SB="$HOME/Applications/Switchblade.app/Contents/MacOS/Switchblade"
"$SB" ext validate config-macos/switchblade/extensions/launchers
"$SB" ext validate config-macos/switchblade/extensions/writing
```

`scripts/ask-docs.sh` expects the local qmd (`127.0.0.1:8199`) and llama.cpp
(`127.0.0.1:8000`) services used by `~/projects/doc-index/ask.py`. Writing
commands use the OpenCode server default model (or set `model` per command).
`launch-ghostty.sh` expects Ghostty at `/Applications/Ghostty.app`.
