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
just pi-sessions-status --audit  # where the hub's bytes are, and duplicate content
just pi-sessions-status --verify-uuids  # is the hub a superset? exits 1 when a host
                                        # holds a session id the hub lacks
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
`--timeout` is how long one host's merge may take (default 3600 s): a first merge
of a multi-GB replica is minutes, and the probe budget would have killed it.

Which machine owns the hub is decided by identity, not by the tree existing: every
Linux replica keeps one at the same path, so the fleet driver only merges into it
when the hub is spelled as a local path, when the host label matches this machine,
or when `PI_SESSIONS_HUB_HERE=1` says so. Otherwise it says which tree it found
and treats the hub as remote. A Windows drive path (`C:\...`, `C:/...`) counts as
a local path, not as `host:path`.

`PI_SESSIONS_SSH` replaces the `ssh` command for every connection the tools make
(parsed like a shell line), for a wrapper such as a jump host or for a host where
an extensionless shim on `PATH` is not executable by name. The suite arrives at
its fake ssh that way; it skips transfers where `rsync` is absent and the link
cases where creating symlinks is not permitted.

A replica is only overwritten once its copy is proven to be a prefix of the hub's,
byte for byte, so anything the replica holds that the hub does not is reported as
`diverged` and left alone. That covers the cases a manifest alone gets wrong: a
replica copy that is longer, and one that is *shorter* but diverged, which the fetch
rule deliberately never brings up and would otherwise be replaced with no copy of
those bytes anywhere. Merging a divergence is a human job.
Two same-length copies with different content cannot be told apart from a manifest,
and nothing overwrites on that basis, so they are neither pushed nor reported.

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
  behind, and that is broken after `--lock-timeout` (3600 s, above the longest
  plausible merge) or immediately with
  `--break-lock`.
- **The active session is never touched.** The file named by `PI_SESSION_FILE`
  is skipped, so a running conversation cannot be clobbered.
- **Sidecars are not synced.** `*.shepherdr-*`, `.last-cleanup`, and the lock
  file stay machine-local.
- **The hub is a superset of every reachable replica, id for id.**
  `--verify-uuids` compares the session ids carried in filenames against the
  hub's: content legitimately differs between hosts (a live session is longer
  here, a damaged one is NULs everywhere), but identity does not, so this is the
  one completeness claim that holds without trusting the merge rules above. It
  also survives hosts that lay the tree out differently, such as macOS folding
  case in project directory names. A replica that has not caught up is reported
  as `host lacks`, which is normal churn; a replica holding an id the hub lacks
  exits 1. An unreachable host is reported as unverified rather than failing, so
  a sleeping laptop does not make the check red. On 2026-12-21 every reachable
  host held nothing the hub lacked.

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
- `just pi-sessions-status --audit` says where the bytes are and whether any of
  them are wasted: content grouped by size, then only the colliding groups are
  hashed, so a 12 GB tree is audited in seconds. On 2026-12-21 it measured
  12.03 GB over 8,648 sync-visible files, made of 7.29 GB flat sessions, 4.73 GB
  legacy per-cwd dirs, and 1.5 MB of subagent artifacts, with 14 byte-identical
  duplicate groups worth 0.1 MB. Nothing worth reclaiming: the tree is real
  content, not copies.
- It also reports **damaged sessions**: files whose first line is not the header
  Pi expects. This matters because a crash during a write can leave a file of the
  right length full of NULs, and nothing in the sync notices: such a file is not a
  prefix of anything, so it is simply carried to every host. On 2026-12-21 that
  found 90 files: 81 real session files costing 200 MB, plus 9 JSONL payloads
  inside legacy cwd dirs that were never sessions. They were last written between
  2026-05-26 and 2026-11-20, and the earlier sample found no copy in any restic
  snapshot. The damage predates the sync work and is filesystem-level, so the
  audit is the thing that surfaces it rather than the sync. Nothing is deleted: a
  damaged file is still a file.
- Their content is gone rather than duplicated elsewhere. All 81 keep their
  session id in the filename, and none of those ids has a readable twin anywhere
  in the archive; the 80 whose bytes could be compared are byte-identical on
  acerpepe and mac-juan as well, so every replica carries the same damage and no
  host holds intact bytes to restore from. The sync cannot make that worse: a
  replacement needs a byte-prefix match, so a NUL-filled copy is a divergence
  that is preserved on both sides, never an overwrite of readable bytes.
- Those files are inert rather than dangerous: `SessionManager.listAll` skips a
  file whose header does not parse and returns the rest (verified against all 90,
  which list as zero sessions with no error). So they cost the sessions they held
  and 200 MB, and they do not disturb `/resume`. Keeping them is the only record
  left of those ids, timestamps, and project paths; quarantining them is tidiness,
  not a fix, and removes what a future forensic pass would need.
- The same report buckets the tree by modification time, which is when a session
  was last appended to, so an old conversation resumed today counts as recent.
  That measures churn rather than age, and churn is what bounds the backup: on
  2026-12-21, 0.60 GB of the 12.05 GB had been written in the previous week and
  2.03 GB in the previous month, so a nightly incremental adds well under a
  gigabyte after deduplication.

## Session lineage

A session header names its parent as an absolute path (`parentSession`), and Pi
joins the `/resume` tree by comparing resolved paths. So the nesting survives a
sync only if that exact path exists on the host that reads it:

- sessions written before the tree moved to `~/dotfiles/pi/agent/sessions` name
  `~/.pi/agent/sessions/...`, which now holds nothing, and appear as roots;
- a session written on macOS names `/Users/...`, a Windows one names a
  drive path, and neither exists on Linux.

`just pi-sessions-lineage` reports all three cases and, with `--apply`, recreates
a missing in-home parent path as a symlink to the file the tree actually holds.
Session files are never edited, and the link is undone by `rm`. It only links
when the header id agrees with the id in the filename, since a legacy filename
can name two different sessions. Paths outside `$HOME` are reported, never
created: a Linux box claiming `/Users/...` would be lying about which host
it is.

Measured on 2026-12-21 over 7,065 sessions: 840 name a parent, 162 of those
paths did not resolve, of which 63 were fixed by linking (the old home) and 93
remain because they name another OS's home.

The fleet run does this per host: after a machine merges and relinks, the driver
runs the repair there (over ssh, or inside a Rex session for a staged host) and
appends `lineage linked N path(s)` to that host's line. A lineage failure is
reported on that host and never fails the sync. Until 2026-12-21 this only ran by
hand, which is why a host could merge for weeks and still show orphaned roots.

## What the picker actually shows

`/resume` lists the direct children of the session directory, keeps the ones
ending in `.jsonl`, and drops any whose first line is not a session header. So
the set that matters is not the file count but the set of header ids each host can
parse, and a symlink into a legacy directory only contributes if its target is
readable.

Measured on 2026-12-21 on every reachable host, using that rule rather than the
sync tooling (a plain `os.listdir` plus `json.loads` of each first line):

| host | entries | listed | unreadable |
|---|---|---|---|
| framearch (hub) | 6,551 | 6,508 | 43 |
| acerpepe | 6,551 | 6,508 | 43 |
| mac-juan | 6,551 | 6,508 | 43 |
| nixos-wsl | 6,550 | 6,507 | 43 |

The id sets carry the same content, not merely the same size: the sorted ids hash
to one value on framearch, acerpepe and mac-juan, and WSL's set differs from it by
exactly one id, the session being written at that moment. The 43 unreadable
entries are the NUL family the audit reports, invisible on every host alike, which
is consistency rather than a per-host defect. There are no dangling links and no
`.conflict-*` copies anywhere in the tree, so no session is hidden behind a link
that does not resolve.

bf-win is absent from that table on purpose: it holds 54 files and lists its own
47 ids, which is the contributor role rather than a partial replica of the
archive.

## Backups

`scripts/backup-to-kingston.sh` includes the whole session tree, and the
framearch restic set covers `~/dotfiles`. Because the tree is large and
append-only, watch repository growth after each prune.

The nightly `framearch-restic` user unit writes to
`sftp:liedelpi:/home/juan/backups/framearch-restic` and then rsyncs that
repository to acerpepe, so one dead machine does not take the backups with it.
Retention is `--keep-daily 7 --keep-weekly 4 --keep-monthly 6` with a weekly
prune. A measured full pass: 1,068,065 files and 306 GiB processed in 1m02s,
6.9 GiB added, 2.3 GiB stored after deduplication and compression.

The repository lives on another machine over Tailscale, which is the one
failure mode worth knowing: a host that is asleep at 02:30 fails the run
outright instead of partially. The unit retries (`Restart=on-failure`,
`RestartSec=15min`, three attempts an hour), and the `OnFailure` template
notifies, so a missed night shows up as a late backup rather than none.

Checking it without a full run:

```bash
systemctl --user list-timers 'framearch-restic*'          # next and last run
journalctl --user -u framearch-restic.service -n 20       # what the last run did
```

`restic` is deliberately not on `PATH` here; take the binary the unit runs so the
client version cannot drift from the repository format:

```bash
R=$(systemctl --user show framearch-restic.service -p ExecStart --value \
      | grep -o '/nix/store/[^ ]*/bin/restic' | head -1)
export RESTIC_PASSWORD_FILE=$HOME/.config/restic/framearch-restic.password
$R -r sftp:liedelpi:/home/juan/backups/framearch-restic snapshots --compact
```

`systemctl --user start framearch-restic.service` blocks for the whole run
(about two minutes), so trigger it in the background rather than inside a
short command timeout.

Both copies were proven to restore rather than merely to exist. On 2026-12-21,
with liedelpi offline, the second copy alone produced a byte-identical prefix of
a live session:

```bash
$R -r sftp:acerpepe:/data/backups/framearch-restic --no-lock restore latest \
  --target "$tmp" --verify \
  --include /home/juan/dotfiles/pi/agent/sessions/<session>.jsonl
```

That restored 1.3 MiB in 1.4 s. A session keeps growing after its snapshot, so
the restored copy being shorter is expected; the check is that the restored
bytes are an exact prefix of the live file (`cmp` against `head -c` of the
snapshot size), which is what proving an append-only backup recoverable means.

Capacity is the mirror's real limit, and the archive is not what fills it. On
2026-12-21 acerpepe's `/data` was 855 GB of 916 GB used with 16 GB free, while
`/data/backups/framearch-restic` accounted for 241 GB of that:
`/data/backups/media-staging` held 442 GB of staged series. At 2.3 GiB stored per
run the mirror had roughly a week of headroom, so removing that staging tree,
rather than pruning snapshots, is what keeps the second copy alive.

The mirror cannot shrink the backup. It used to be a one-liner —
`ssh liedelpi rsync -a --delete <dir>/ acerpepe:<dir>/` — and that `--delete`
removes whatever the destination has and the source lacks, so a source restored
by hand, or coming back partial after a crash, would replace the complete copy
with a copy of the damage. It is now `scripts/framearch-mirror.sh`, which refuses
(exit 3) when liedelpi does not answer, when the source repository does not open,
or when the source holds fewer snapshot files than the destination, and says
`nothing was deleted` when it refuses. A refusal is the guard working, not a
fault: check both sides before doing anything else.

```bash
# Snapshot count per copy; --json because the table has a header, so wc -l lies.
$R -r sftp:liedelpi:/home/juan/backups/framearch-restic snapshots --json \
  | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))'
$R -r sftp:acerpepe:/data/backups/framearch-restic snapshots --json \
  | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))'
```

While liedelpi was off the wire on 2026-12-21 the nightly run could not reach its
repository at all, so no snapshot was taken: the last one was 13:57 that day and
the acerpepe copy was current to it. Writing to the acerpepe copy during the
outage was deliberately avoided — it would fork the repository, and the guard
would then correctly refuse every mirror until someone reconciled the two by
hand. `~/datastore` kept its separate weekly Google Drive mirror throughout.

The retry policy lives in the unit, and this host deploys that unit through the
NixOS system module, so it only changes at a `just nixos-switch`. To cover the
window before such a rebuild, the same four settings can be activated for the
user unit with a drop-in at
`~/.config/systemd/user/framearch-restic.service.d/retry.conf` plus
`systemctl --user daemon-reload`; delete the file once the rebuilt unit carries
them. Check what actually took effect with `RestartUSec` rather than
`RestartSec`, which systemd accepts as input but does not report:

```bash
systemctl --user show framearch-restic.service -p Restart -p RestartUSec -p StartLimitBurst --value
```

## Platform notes

- A session header stores an absolute `cwd`, so a session created on macOS opens
  on Linux only through Continue/Fork.
- macOS is case-insensitive: `-projects-x/` and `-Projects-x/` are one directory
  there. The sync pairs paths by case-folded identity so files do not bounce
  between spellings; `--case-insensitive-local` forces that behaviour.
