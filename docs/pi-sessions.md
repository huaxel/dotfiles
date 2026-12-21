# Pi sessions across machines

Pi keeps a session per conversation as an append-only JSONL file under
`$PI_CODING_AGENT_SESSION_DIR` (`~/dotfiles/pi/agent/sessions` on every Unix
host here). Pi lists only the direct children of that directory, so older
sessions that still sit in the `--<cwd>--/` layout are invisible until they are
linked into the root. This page describes how one canonical tree is kept across
the fleet.

## Layout

| Host | Role | Transport |
|---|---|---|
| framearch | hub: canonical copy | local |
| acerpepe, liedelpi | replicas | ssh |
| mac-juan | replica | ssh (when awake); Rex on 7297 works too |
| nixos-wsl | replica | Rex only: inside WSL, MagicDNS names do not resolve and its key is not in the hub's `authorized_keys`, so the hub drives it (fetch and send both work) |
| bf-win | contributor | Rex only: no rsync, so it sends sessions but cannot receive the archive |

`scripts/pi_sessions_lib.py` holds the host table and the ssh/Rex plumbing used
by both tools. Add a machine there once, and every command picks it up.

## Tools

```bash
just pi-sessions-status          # per-host counts and pending work; --no-rex for a quick look
                                 # Rex hosts report fetch=/send= computed here from a manifest
just pi-sessions-sync --dry-run  # plan for this machine against the hub
just pi-sessions-sync            # merge this machine with the hub
just pi-sessions-sync-all        # merge every machine, then relink
just pi-sessions-link-legacy     # expose legacy per-cwd sessions in the flat root
```

`--only HOST` restricts the fleet command; `--jobs N` fans transfers out;
`--push-back` also sends a Rex replica the sessions it lacks (off by default, and
incremental: it asks for a manifest first and transfers nothing when the replica
is complete);
`--full-stage` copies a Rex host's whole tree instead of only the sessions the hub
lacks (the fallback when a host has no GNU `find -printf`).
`--settle-seconds N` leaves Rex transfers of files written in the last N seconds
(default 120) to the next run; `--settle-seconds 0` sends them anyway.

A Rex host is asked for a path/size manifest first, so an up-to-date WSL replica
costs a few seconds and a few kilobytes instead of a 12 GB copy.

## Guarantees

- **Nothing is deleted.** The merge is a union: missing files are copied each
  way, and a file that is a byte-prefix of the other (an append-only session
  that was continued elsewhere) is replaced by the longer copy.
- **Divergence is preserved.** When both sides changed the same session, the hub
  copy stays canonical and the other is kept beside it as
  `<file>.conflict-<host>` on both sides.
- **One writer at a time.** A real run takes `<hub>/.pi-sessions-sync.lock`.
  Another host is refused instead of interleaving. The lock is released on a
  normal exit, on an exception, and on SIGTERM/SIGINT; only SIGKILL leaves it
  behind, and that is broken after `--lock-timeout` (900 s) or immediately with
  `--break-lock`.
- **The active session is never touched.** The file named by `PI_SESSION_FILE`
  is skipped, so a running conversation cannot be clobbered.
- **Sidecars are not synced.** `*.shepherdr-*`, `.last-cleanup`, and the lock
  file stay machine-local.

A staged merge (`nixos-wsl`, `bf-win`) runs with `--push-only`: its copy is
throwaway, so pulling the archive into it would copy gigabytes for nothing. A
Rex host is first asked for a path/size/mtime manifest, and only files the hub
lacks, holds a shorter version of, or holds an older version of are fetched.
A host copy that is both shorter *and* older is the replica's stale prefix, not
a divergence, so it stays behind; `--full-stage` copies everything when you want
certainty, for example before trusting a host you have not synced in months.

A session that is still being appended is not transferred in either direction.
The staged transports copy whole files, so moving a growing one costs its full
size and can only be an earlier prefix of what the next run would send: a
66 MB session mid-conversation would cross the wire on every fleet run. Both
directions wait until the file has been quiet for `--settle-seconds` and report
the count as `settling=` in `pi-sessions-status` (or "still being written" in a
run's summary) instead of dropping it silently. SSH hosts are unaffected: rsync
sends only the delta, so a live session costs a few kilobytes there.

## Legacy sessions

Pi 1.10 writes flat `<timestamp>_<id>.jsonl` files; older versions wrote them
under `--<absolute-cwd>--/`. `pi-sessions-link-legacy.py --apply` adds relative
symlinks in the flat root, leaving originals and `parentSession` paths intact.
When two different sessions share a filename, the one whose name carries its own
header id keeps the name and the other is linked as
`<timestamp>_<header-id>.jsonl`; only identical header ids count as duplicates.

## Keep it lean

- Sessions are append-only JSONL, so the sync transfers only the appended tail
  with `rsync --append-verify`; sessions themselves are never compressed or
  pruned. Keeping old sessions is a deliberate choice for stats and traces.
- btrfs on framearch compresses this tree (`compress=zstd:3`), so the reported
  size overstates disk use.
- A host short on space can stay a contributor (Windows today) or receive only a
  hot subset. It then loses `/resume` entries for the sessions it does not hold.

## Backups

`scripts/backup-to-kingston.sh` includes the whole session tree, and the
framearch restic set covers `~/dotfiles`. Because the tree is large and
append-only, watch repository growth after each prune.

## Platform notes

- A session header stores an absolute `cwd`, so a session created on macOS opens
  on Linux only through Continue/Fork.
- macOS is case-insensitive: `-projects-x/` and `-Projects-x/` are one directory
  there. The sync pairs paths by case-folded identity so files do not bounce
  between spellings; `--case-insensitive-local` forces that behaviour.
