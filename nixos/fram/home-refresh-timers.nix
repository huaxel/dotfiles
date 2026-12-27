# The Tenderpad refresh timers.
#
# The five ported Arch timers are here, plus the weekly public snapshot
# refresh added after the manual refresh worked. `ted-refresh` and `bda-refresh`
# are deliberately still Arch units, because their effective command does not
# come from their base unit file: a stack of numbered drop-ins resets and
# re-sets `ExecStart` to a per-experiment build under
# `~/.local/share/tenderpad/<feature-hash>/`:
#
#   ted-refresh: 55-batch-field-coverage  -> batch-field-coverage/ted-ingest
#                57-ted-explicit-estimate -> ted-explicit-estimate-b1bbdbb6d95f/ted-ingest
#   bda-refresh: 55-batch-field-coverage  -> batch-field-coverage/bosa-ingest
#                56-bda-entity            -> bda-entity-5520aeab32a6/bosa-ingest
#
# The last number wins, so what actually runs is a 157-160 MB scratch build
# chosen by an experiment, not by the repository. Encoding that hash in Nix
# would pin a scratch artifact forever and break the day it is pruned, and
# guessing that the base `just` recipe is authoritative would silently change
# which ingest code runs. Both need an answer from the owner of the experiment;
# until then those two stay hand-managed and keep working.
#
# The five ported below have no such overlay: one `just` recipe, or a python
# script, or (kbo-stage) a pinned source checkout.
{ config, lib, pkgs, ... }:

let
  home = config.home.homeDirectory;
  repo = "${home}/aanbestedingen";
  data = "${home}/datastore/aanbestedingen";
  tenderpad = "${home}/.local/share/tenderpad";

  # `derived-graph.py` imports duckdb; one interpreter for every script keeps
  # them from drifting apart.
  python = pkgs.python3.withPackages (ps: [ ps.duckdb ]);

  binPath = lib.makeBinPath [ pkgs.bash pkgs.coreutils pkgs.git pkgs.just ];

  # Same rule as `aanbestedingen-api`: the code that runs must be the code that
  # was reviewed, and `.pi` todo bookkeeping is not code. Measured 2026-12-08:
  # the whole-tree version kept the API down over six moved todo notes.
  repoPreflight = pkgs.writeShellScript "aanbestedingen-repo-preflight" ''
    set -eu
    cd ${repo}
    test "$(${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)" = main
    ${pkgs.git}/bin/git diff --quiet -- . ':(exclude).pi'
    ${pkgs.git}/bin/git diff --quiet --cached -- . ':(exclude).pi'
    test -s ${data}/stores/tenders.duckdb
  '';

  # kbo-stage runs from its own checkout, and its Arch preflight was stricter:
  # clean as a whole, because that checkout exists only to build this stage.
  kboPreflight = pkgs.writeShellScript "kbo-stage-preflight" ''
    set -eu
    cd ${tenderpad}/kbo-stage/source
    test "$(${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)" = main
    test -z "$(${pkgs.git}/bin/git status --porcelain)"
  '';

  # `just` recipes build with rustup's cargo and the repository's pinned
  # toolchain, so RUSTUP_TOOLCHAIN must not leak in from the environment.
  justRefresh = recipe: args: pkgs.writeShellScript "aanbestedingen-${recipe}" ''
    set -eu
    cd ${repo}
    unset RUSTUP_TOOLCHAIN
    exec ${pkgs.just}/bin/just ${recipe} ${lib.escapeShellArgs args}
  '';

  # The public snapshot refresh runs cargo, pnpm/Node, Docker and the smoke
  # check as well as `just`; name every tool here so a service PATH cannot
  # silently lose one. pnpm 10 matches the lockfile and the toolchain the
  # manual release used on this host. pnpm's bin shims call sed, and the smoke
  # script calls grep/awk, which NixOS does not fold into coreutils.
  snapshotPath = lib.concatStringsSep ":" [
    "${home}/.cargo/bin"
    (lib.makeBinPath [
      pkgs.bash
      pkgs.coreutils
      pkgs.curl
      pkgs.docker-client
      pkgs.gawk
      pkgs.gcc
      pkgs.git
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
      pkgs.just
      pkgs.nodejs_26
      pkgs.pnpm_10
      pkgs.python3
    ])
  ];

  # The refresh script itself refuses a dirty or unpushed main and missing
  # stores; fail those before spending a build. Unlike the older ported timers
  # it checks the whole tree, because that is what the publish script requires.
  publicSnapshotPreflight = pkgs.writeShellScript "aanbestedingen-public-snapshot-preflight" ''
    set -eu
    cd ${repo}
    test "$(${pkgs.git}/bin/git rev-parse --abbrev-ref HEAD)" = main
    test -z "$(${pkgs.git}/bin/git status --porcelain)"
    test "$(${pkgs.git}/bin/git rev-parse HEAD)" = "$(${pkgs.git}/bin/git rev-parse origin/main)"
    test -s ${data}/stores/tenders.duckdb
    test -s ${data}/kbo/kbo_enrich.duckdb
  '';

  publicSnapshotRefresh = pkgs.writeShellScript "aanbestedingen-refresh-public-snapshot" ''
    set -eu
    cd ${repo}
    unset RUSTUP_TOOLCHAIN
    # Interactive shells export CLOUDFLARE_API_TOKEN without the account scope
    # wrangler needs; the host's saved OAuth login is the one that works.
    unset CLOUDFLARE_API_TOKEN
    # docker-credential-desktop is not installed here; an empty config lets
    # Docker build and probe without looking for the helper.
    docker_config="$(${pkgs.coreutils}/bin/mktemp -d -t tenderpad-docker.XXXXXX)"
    trap '${pkgs.coreutils}/bin/rm -rf "$docker_config"' EXIT
    printf '{}\n' >"$docker_config/config.json"
    export DOCKER_CONFIG="$docker_config"
    ${pkgs.just}/bin/just refresh-public-snapshot "$@"
  '';

  pythonUnit = script: extraArgs: "${python}/bin/python3 ${data}/manifests/${script}${extraArgs}";

  # One shape for every timer: oneshot, persistent so a missed window runs at
  # the next boot, and a failure notification through the template below.
  mkTimer = { description, exec, extraService ? { }, timer }: {
    systemd.user.services = {
      "aanbestedingen-${timer.name}" = {
        Unit = {
          Description = description;
          OnFailure = [ "aanbestedingen-notify@%n.service" ];
        };
        Service = {
          Type = "oneshot";
          Environment = [ "PATH=${binPath}:${home}/.cargo/bin" ];
        } // extraService // { ExecStart = exec; };
      };
    };
    systemd.user.timers."aanbestedingen-${timer.name}" = {
      Unit.Description = description;
      Timer = {
        inherit (timer) OnCalendar;
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  awards = mkTimer {
    description = "Aanbestedingen awards window refresh";
    exec = justRefresh "refresh-award-window" [ "90" "${data}/stores/tenders.duckdb" ];
    extraService = {
      WorkingDirectory = repo;
      ExecStartPre = "${repoPreflight}";
    };
    timer = { name = "awards-refresh"; OnCalendar = "Sun 07:00"; };
  };

  motherduckSync = mkTimer {
    description = "Copy local Tenderpad data into the service-owned MotherDuck database";
    exec = justRefresh "sync-motherduck" [ "md:tenderpad_api" ];
    extraService = {
      WorkingDirectory = repo;
      ExecStartPre = "${repoPreflight}";
      Environment = [ "PATH=${binPath}:${python}/bin:${home}/.cargo/bin" ];
      EnvironmentFile = [ "${home}/.config/aanbestedingen/motherduck.env" ];
      ExecStartPost = "${pkgs.systemd}/bin/systemctl --user restart aanbestedingen-api.service";
      TimeoutStartSec = "20min";
    };
    timer = { name = "motherduck-sync"; OnCalendar = "*-*-* 09:45"; };
  };

  publicSnapshot = mkTimer {
    description = "Build and publish a fresh public snapshot";
    exec = publicSnapshotRefresh;
    extraService = {
      WorkingDirectory = repo;
      ExecStartPre = "${publicSnapshotPreflight}";
      Environment = [ "PATH=${snapshotPath}" ];
      TimeoutStartSec = "60min";
      NoNewPrivileges = true;
    };
    # Sunday after the daily ingests and the morning datastore checks, so the
    # stores are fresh and the build is not competing with a data refresh.
    timer = { name = "public-snapshot"; OnCalendar = "Sun 11:00"; };
  };

  kboStage = mkTimer {
    description = "Stage and verify a new KBO full export (no activation)";
    exec = lib.concatStringsSep " " [
      "${python}/bin/python3" "${tenderpad}/kbo-stage/kbo_stage.py"
      "${data}/kbo"
      "${data}/favv/raw/2026-11-16"
      "${home}/.local/state/tenderpad/kbo-stage"
    ];
    extraService = {
      WorkingDirectory = "${tenderpad}/kbo-stage/source";
      ExecStartPre = "${kboPreflight}";
      # Its scratch space is its own directory, not a shared /tmp, and four
      # build jobs is what the Arch unit allowed.
      Environment = [
        "PATH=${binPath}:${home}/.cargo/bin"
        "TMPDIR=${tenderpad}/kbo-stage/tmp"
        "CARGO_BUILD_JOBS=4"
      ];
      # The datastore is the input being verified; staging writes elsewhere.
      ReadOnlyPaths = [ data ];
      NoNewPrivileges = true;
      UMask = "0077";
      TimeoutStartSec = "90min";
    };
    timer = { name = "kbo-stage"; OnCalendar = "*-*-* 10:00"; };
  };

  datastoreIndex = mkTimer {
    description = "Aanbestedingen datastore manifest index";
    exec = pythonUnit "datastore-index.py" "";
    timer = { name = "datastore-index"; OnCalendar = "*-*-* 09:15:00"; };
  };

  noticeGraph = mkTimer {
    description = "Aanbestedingen derived notice graph";
    exec = pythonUnit "derived-graph.py" "";
    timer = { name = "notice-graph"; OnCalendar = "*-*-* 09:05:00"; };
  };

  datastoreCheck = mkTimer {
    description = "Aanbestedingen datastore self-check";
    exec = pythonUnit "datastore-check.py" " --selftest --hash";
    timer = { name = "datastore-check"; OnCalendar = "*-*-* 09:30:00"; };
  };
in
{
  # mkMerge, not `imports`: each entry is a plain config fragment rather than a
  # module file, and merging them here keeps the list of timers in one place.
  config = lib.mkMerge [
    # Failure mail, as on Arch: one template the services point at through
    # `OnFailure`. The script is the user's own, under ~/.config.
    {
      systemd.user.services."aanbestedingen-notify@" = {
        Unit.Description = "Aanbestedingen refresh failure notification for %i";
        Service = {
          Type = "oneshot";
          ExecStart = "${home}/.config/aanbestedingen/notify-failure.sh %i";
        };
      };
    }
    awards
    motherduckSync
    publicSnapshot
    kboStage
    datastoreIndex
    noticeGraph
    datastoreCheck
  ];
}
