# GitHub Actions self-hosted runners.
#
# These need no registration token, because the runner state survived the
# migration: each directory still holds `.runner` and `.credentials`, so the
# listener reconnects with the identity it already had. Measured 2026-12-08:
# all three reach "√ Connected to GitHub" and "Listening for Jobs" with the
# environment below.
#
# Three runner directories are deliberately absent:
#
#   * `/opt/actions-runner-four-prices` and `~/actions-runner-jit` have no
#     `.runner` at all;
#   * `~/actions-runner-aanbestedingen` has state, but GitHub reports
#     "The runner registration has been deleted from the server". That is
#     correct behaviour, not damage: the repository's workflow asks for the
#     `aanbestedingen-ephemeral` label and runs one job per registration, so
#     `ci-jit-dispatcher@.service` minted a fresh JIT runner each time. A
#     persistent service there would either sit idle or fight the dispatcher;
#     porting the dispatcher is its own piece of work (it needs a token-minting
#     path and the `jit` label machinery).
#
# The runner is a self-contained .NET application plus a bundled node for
# `RunnerService.js`, so two Arch assumptions have to be replaced:
#
#   * it dlopens ICU. On Arch that came from `/usr/lib`; here `pkgs.icu` goes on
#     `LD_LIBRARY_PATH` (measured: without it the listener aborts with
#     "Couldn't find a valid ICU package"; with icu4c-78.3 it prints 2.338.2).
#     Invariant globalization would also work and is deliberately not used, since
#     it changes culture-aware formatting inside jobs;
#   * `runsvc.sh` resolves everything relative to the working directory
#     (`./externals/node24/bin/node ./bin/RunnerService.js`), so it must run with
#     `WorkingDirectory` set to the runner's own directory, and it is invoked
#     through store `bash` rather than relying on its `#!/bin/bash` shebang.
{ config, lib, pkgs, ... }:

let
  user = "juan";

  # The listener is a self-contained .NET app that dlopens its runtime libraries
  # from the host. Arch supplied them from /usr/lib; NixOS has no such directory,
  # and `ldd bin/Runner.Listener` with an empty LD_LIBRARY_PATH names exactly these
  # (measured 2027-01-01 on fram: libicu, libz, libssl/libcrypto, libkrb5,
  # libstdc++, libunwind — with this set, 0 unresolved). ICU alone is not enough:
  # the unit aborts in GlobalizationMode with the same "Couldn't find a valid ICU
  # package" message that a missing libstdc++ produces, which is what sent the
  # first diagnosis down the wrong path.
  runnerLibs = lib.makeLibraryPath [
    pkgs.icu
    pkgs.zlib
    pkgs.openssl
    pkgs.krb5
    pkgs.stdenv.cc.cc.lib
    pkgs.libunwind
  ];

  # Path for the runner process and for the jobs it launches: the user's own
  # tool dirs first (mise, cargo, uv), then the store tools a workflow expects.
  runnerPath = lib.concatStringsSep ":" [
    "/home/${user}/.local/bin"
    "/home/${user}/.cargo/bin"
    "/etc/profiles/per-user/${user}/bin"
    (lib.makeBinPath [
      pkgs.bash
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.git
      pkgs.gnutar
      pkgs.gzip
      pkgs.jq
      pkgs.which
    ])
    "/run/current-system/sw/bin"
  ];

  mkRunner = { repo, agent, dir }: {
    description = "GitHub Actions Runner (${repo}) ${agent}";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    unitConfig = {
      # A stale credential is a restart loop otherwise; a handful of attempts is
      # enough to ride out a network blip at boot.
      StartLimitIntervalSec = 300;
      StartLimitBurst = 5;
    };
    serviceConfig = {
      User = user;
      Group = "users";
      WorkingDirectory = dir;
      # Keep runner jobs in the shared CI slice and make them the first OOM
      # candidates. Without this, user services carry oom_score_adj=200 while a
      # runner sits at 0, so earlyoom killed atuin/rex/opencode instead of the
      # retryable test job (measured 2026-12-24, three runners at infinity).
      Slice = "ci-runners.slice";
      OOMScoreAdjust = 500;
      # The tarball ships the service entrypoint as `bin/runsvc.sh`; only
      # `svc.sh install` copies it to the runner root, and these units are
      # declared rather than installed, so the copy never happens and the unit
      # died with status 127 ("No such file or directory", measured 2027-01-01).
      ExecStart = "${pkgs.bash}/bin/bash ${dir}/bin/runsvc.sh";
      # GitHub's own svc.sh unit: the service forwards SIGTERM to the listener so
      # a job is not killed mid-run on stop or restart.
      KillMode = "process";
      KillSignal = "SIGTERM";
      TimeoutStopSec = "5min";
      Restart = "on-failure";
      RestartSec = 10;
      Environment = [
        "HOME=/home/${user}"
        "LANG=en_US.UTF-8"
        "PATH=${runnerPath}"
        "LD_LIBRARY_PATH=${runnerLibs}"
      ];
    };
  };
in
{
  users.groups.actions-runner = { };
  users.users.actions-runner = {
    isSystemUser = true;
    group = "actions-runner";
    home = "/var/lib/belpolsim-runner";
  };

  # One bounded cgroup for the persistent runners. The jobs are retryable and
  # their memory use is what pushed the workstation into global OOM on
  # 2026-12-24 (tests + a GPU benchmark + this slice). 28 GiB high throttles
  # first, 36 GiB max kills inside the slice before the kernel or earlyoom has
  # to choose among desktop and model-serving services.
  systemd.slices."ci-runners" = {
    description = "GitHub Actions runner jobs (bounded so CI cannot take down the workstation)";
    sliceConfig = {
      MemoryHigh = "28G";
      MemoryMax = "36G";
    };
  };

  systemd.services = {
    # Service names follow the runner's own convention
    # (`actions.runner.<owner>-<repo>.<agent>`), so a machine that still has the
    # Arch units keeps the same identity in `systemctl` output.
    "actions.runner.huaxel-ai-job-search-private.framearch-juan-ai-job-search" = mkRunner {
      repo = "huaxel/ai-job-search-private";
      agent = "framearch-juan-ai-job-search";
      dir = "/opt/actions-runner-ai-job-search";
    };

    "actions.runner.huaxel-belpolsim.framearch-juan-belpolsim" = let
      state = "/var/lib/belpolsim-runner";
    in {
      description = "BelPolSim isolated GitHub Actions runner";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      unitConfig = {
        # An unprovisioned host must not fall back to juan's registration or HOME.
        ConditionPathExists = map (name: "${state}/${name}") [
          ".runner" ".credentials" ".credentials_rsaparams"
        ];
        # A revoked registration is a restart loop otherwise; a handful of
        # attempts rides out a network blip at boot instead of parking the unit
        # in `failed` until someone starts it by hand (same budget as mkRunner).
        StartLimitIntervalSec = 300;
        StartLimitBurst = 5;
      };
      environment = { HOME = state; RUNNER_ROOT = state; };
      # Jobs bring their own toolchain: only store basics are on this PATH, so a
      # workflow that assumes host tools (nix, node, pnpm) fails on purpose
      # rather than reaching into the operator's profile.
      path = with pkgs; [ bash coreutils curl git gnutar gzip jq ];
      serviceConfig = {
        User = "actions-runner";
        Group = "actions-runner";
        Slice = "ci-runners.slice";
        OOMScoreAdjust = 500;
        StateDirectory = "belpolsim-runner";
        StateDirectoryMode = "0700";
        WorkingDirectory = state;
        ExecStart = "${pkgs.github-runner}/bin/Runner.Listener run --startuptype service";
        # KillMode stays at the default (control-group) on purpose: unlike the
        # juan-owned units, a stop must not leave job processes behind in this
        # cgroup. A run in progress is therefore killed, not drained.
        KillSignal = "SIGINT";
        TimeoutStopSec = "5min";
        Restart = "on-failure";
        RestartSec = 10;
        UMask = "0077";
        ProtectHome = true;
        ProtectSystem = "strict";
        PrivateDevices = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        InaccessiblePaths = [ "-/run/docker.sock" "-/run/podman/podman.sock" ];
      };
    };

    "actions.runner.huaxel-nursultan-web.framearch-juan-nursultan" = mkRunner {
      repo = "huaxel/nursultan-web";
      agent = "framearch-juan-nursultan";
      dir = "/home/${user}/actions-runner-nursultan";
    };

    # This repository's own gate (`.github/workflows/ci.yml`, `just ci-public`).
    # Unlike the units above, its registration does not exist yet, so it carries
    # the belpolsim unit's ConditionPathExists: an unregistered directory parks
    # the unit as inactive instead of burning mkRunner's 5-in-300s start limit
    # and then sitting in `failed` until someone starts it by hand. Register
    # first, then switch — see docs/dotfiles-ci-runner.md.
    "actions.runner.huaxel-dotfiles.framearch-juan-dotfiles" = let
      dir = "/home/${user}/actions-runner-dotfiles";
    in
    lib.mkMerge [
      (mkRunner {
        repo = "huaxel/dotfiles";
        agent = "framearch-juan-dotfiles";
        inherit dir;
      })
      {
        unitConfig.ConditionPathExists = map (name: "${dir}/${name}") [
          ".runner"
          ".credentials"
          ".credentials_rsaparams"
        ];
      }
    ];
  };
}
