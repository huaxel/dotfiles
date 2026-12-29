# Alfred snapshot

Restore point for the Alfred 5 setup before trialling Switchblade.
`alfred-backup-2026-12-29.tar.gz` contains, from
`~/Library/Application Support/Alfred/Alfred.alfredpreferences`:

- `workflows/` — all 8 installed workflows (custom `Local Search`,
  `App Launchers`, plus Shimmering Obsidian, Writing Assistant, AirPods
  Connector, Color Picker, System Settings Explorer, Share with AirDrop)
- `snippets/` — the `Alfred-Everyday` snippet collection
- `preferences/` — features, local prefs and workflow prefs

Stored as an archive so the vendored workflow scripts and image assets stay
out of ShellCheck and the normal code diff. Not included: Powerpack licence
data (`powerpack.*.dat`), caches, history, databases, themes, and the
`~/Library/Application Support/Alfred` root files. The kingston backup
(`scripts/backup-to-kingston.sh`) still covers the full directory.

## Restore

Quit Alfred, then extract the archive over the preferences folder:

```sh
dst="$HOME/Library/Application Support/Alfred/Alfred.alfredpreferences"
tar -xzf ~/dotfiles/config-macos/alfred/alfred-backup-2026-12-29.tar.gz -C "$dst"
```

Workflow scripts use absolute paths into `~/projects/doc-index`,
`~/projects/photo-index`, and `/Applications/...`; workflow folder UUID names
are preserved so Alfred's local preferences keep pointing at them.
