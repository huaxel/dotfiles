# Atuin 18.28 with two fixes the release lacks, used by both clients (home
# profile) and the sync server (nixos/fram/atuin-server.nix).
#
#  - atuinsh/atuin#4917: with thread capture on, the daemon wedges its sidecar
#    sqlite pool once many agent sessions exist, and every `atuin threads`
#    command then fails with "pool timed out while waiting for an open
#    connection". The patch is upstream PR #4932.
#  - The server reads a page of records through axum's `Json` extractor, which
#    carries axum's 2 MiB default body limit. A page is up to 100 records and a
#    single session record can be hundreds of KiB, so legitimate uploads were
#    rejected with 413 while `max_record_size` advertises 1 GiB. The patch adds a
#    `max_request_size` setting (default 64 MiB) and applies it as a
#    `DefaultBodyLimit` layer.
#  - Pruning old ai-session records leaves holes in each host/tag idx series.
#    Stock sync_download scans holes one by one with `first_gap`, which is
#    quadratic on a sparse series (a 1.3M-hole prune pinned the daemon in sync
#    for hours), and fresh clients guess missing indices. The patch downloads
#    only records after the local tail and walks server-existing records page by
#    page (`stream_from`).
#
# All apply cleanly to the 18.28.0 tag. Once a release carries them, delete this
# file and refer to pkgs.atuin again.
{ atuin }:

atuin.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    ./atuin-4917-threads-pool.patch
    ./atuin-max-request-size.patch
    ./atuin-sparse-sync.patch
  ];
})
