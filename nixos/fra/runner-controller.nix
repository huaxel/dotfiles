# Aanbestedingen ephemeral CI runner controller.
#
# The `aanbestedingen-ephemeral` label that the repository's `ci.yml` asks for is
# served by this controller: it mints a JIT runner, boots one single-job KVM
# guest, hands the runner over, and tears everything down. With the migration to
# NixOS that automation disappeared, and the repository currently reports
# `total_count: 0` runners — so its CI has no capacity until this is enabled.
#
# The controller itself is a small Rust crate in the `~/aanbestedingen` checkout
# (`infra/runner-controller`), not in this repository, so it is an external
# artifact like the Halo Box build: `binary` points at a build the operator
# produced. It builds in seconds:
#
#   nix shell nixpkgs#gcc -c cargo build --release
#
# Three things about running it unmodified on NixOS are measured, not assumed:
#
#   * it calls absolute `/usr/bin/<cmd>` paths (`virsh`, `xorriso`, `nft`,
#     `iptables`, `qemu-img`, `ssh-keygen`, `mkfifo`, `systemctl`, `ip`, …).
#     `services.envfs` resolves those names from the *caller's* PATH — verified:
#     with a PATH holding only coreutils, `/usr/bin/mkfifo` runs and
#     `/usr/bin/virsh` does not. So the unit's PATH is what makes the crate work,
#     and no patching is needed;
#   * `pkgs.iptables`' `bin/iptables` resolves to `xtables-nft-multi`, i.e. the
#     nftables backend. That is required here: legacy rules are invisible to this
#     host's nftables firewall, so a legacy binary would leave the guest
#     isolation silently unapplied rather than failing;
#   * the domain is defined with a static DAC label of uid/gid 949 and the crate
#     rejects any other value, so the account and group are declared rather than
#     left to bare numbers.
#
# Disabled by default, and deliberately so: it cannot do anything useful until
# three root-owned inputs exist, none of which can be declared in Nix. See the
# activation checklist in docs/nixos-framearch-migration.md.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.framearchRunnerController;

  # Every `/usr/bin/<name>` the crate invokes, in one PATH. `gh` is not here: the
  # crate takes it from the configuration as an absolute store path.
  controllerPath = pkgs.symlinkJoin {
    name = "framearch-runner-controller-path";
    paths = with pkgs; [
      coreutils # cat head mkfifo sha256sum sleep true yes env
      iproute2 # ip
      iptables # iptables (nft backend)
      nftables # nft
      # qemu-utils, not qemu: only `qemu-img` is called, and the full qemu
      # package drags every target's firmware into the system closure.
      qemu-utils # qemu-img
      openssh # ssh ssh-keygen
      systemd # systemctl systemd-run
      libvirt # virsh
      xorriso # xorriso
      util-linux # runuser
    ];
  };

  # The controller accepts only the `gh` path compiled into it, and it is built
  # outside this flake. `pkgs.gh` moves on nixpkgs updates, which silently
  # stopped CI on 2026-12-25. A fixed-output fetch does not: its store path
  # depends only on this name and hash, never on nixpkgs. The upstream binary is
  # static, so it needs nothing else from the store.
  #
  # To update: change version and hash (`nix store prefetch-file --unpack URL`),
  # run `just nixos-runner-controller`, then `just nixos-switch`.
  ghVersion = "2.108.0";
  ghClient = pkgs.fetchzip {
    name = "aanbestedingen-runner-gh-${ghVersion}";
    url = "https://github.com/cli/cli/releases/download/v${ghVersion}/gh_${ghVersion}_linux_amd64.tar.gz";
    hash = "sha256-G4iUKUTcvFjSNtZqBgmraXbelzjjTYb0qFhHNtIFZK0=";
  };

  configFile = (pkgs.formats.json { }).generate "aanbestedingen-runner-config.json" {
    base_image_path = "${cfg.storageDir}/base.img";
    base_image_sha256 = cfg.baseImageSha256;
    runner_tar_path = "${cfg.storageDir}/actions-runner.tar.gz";
    runner_tar_sha256 = cfg.runnerTarSha256;
    # The crate validates these against 949 and refuses anything else.
    qemu_uid = 949;
    qemu_gid = 949;
    # The domain XML pins the QEMU binary. NixOS publishes the emulators libvirt
    # knows about as stable symlinks under /run/libvirt/nix-emulators, explicitly
    # "for using in <emulator> section of xml configs". /usr/bin is not an option
    # here: it is an envfs view resolved from the caller's PATH, so libvirt found
    # no /usr/bin/qemu-system-x86_64 and refused to define the domain.
    qemu_emulator = "/run/libvirt/nix-emulators/qemu-system-x86_64";
    physical_interface = cfg.physicalInterface;
    state_dir = cfg.stateDir;
    storage_dir = cfg.storageDir;
    gh_user = cfg.ghUser;
    credential_source = "token-file";
    token_file = cfg.tokenFile;
    gh_config_dir = "${cfg.stateDir}/gh-config";
    gh_home = "${cfg.stateDir}/gh-home";
    # A store path, not `gh` from PATH: the crate passes this to `runuser`
    # directly and the Arch deployment pinned it the same way.
    gh_binary = "${cfg.ghClient}/bin/gh";
    github_repo = cfg.githubRepo;
    runtime_max_seconds = 3300;
    gateway_ip = "198.18.234.1";
    guest_ip = "198.18.234.2";
    netmask = "255.255.255.248";
    dns_ip = "1.1.1.1";
    guest_memory_mib = cfg.guestMemoryMiB;
    label_mode = cfg.labelMode;
  };

  # Shared by all three invocations. `ProtectHome=tmpfs` stays: the token mode
  # runs `gh` with its own GH_CONFIG_DIR, so nothing under $HOME is read.
  commonServiceConfig = {
    User = "root";
    UMask = "0077";
    LimitCORE = 0;
    NoNewPrivileges = true;
    MemoryMax = "256M";
    MemorySwapMax = 0;
    ProtectHome = "tmpfs";
    ProtectSystem = "strict";
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    PrivateTmp = true;
    RuntimeDirectory = "aanbestedingen-runner";
    RuntimeDirectoryMode = "0700";
    # The lease and its locks outlive one invocation; the starter starts `run`
    # as a separate unit.
    RuntimeDirectoryPreserve = "yes";
    ReadWritePaths = [ cfg.stateDir cfg.storageDir "/run/aanbestedingen-runner" ];
  };
in
{
  options.services.framearchRunnerController = {
    enable = lib.mkEnableOption ''
      the Aanbestedingen ephemeral CI runner controller. Only enable it once
      base.img, actions-runner.tar.gz and the GitHub token file exist
    '';

    binary = lib.mkOption {
      type = lib.types.path;
      description = ''
        Controller build. It lives in the aanbestedingen checkout, so it is built
        by the operator rather than from this flake. Two constraints, both
        measured: the controller only accepts the `gh` path compiled into it,
        so build with `TENDERPAD_RUNNER_GH_BINARY` set to this module's
        `''${ghClient}/bin/gh` (check with `--print-gh-binary`); and link it
        statically (`-C target-feature=+crt-static` against glibc.static) and
        install it outside /home, because a `nix shell` build depends on
        unrooted store paths that nix-gc removes and the units run with
        `ProtectHome=tmpfs`.
      '';
    };

    ghClient = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = ghClient;
      description = ''
        GitHub client the controller is compiled against. Read by
        `just nixos-runner-controller`, so the build and the rendered config
        cannot name different paths.
      '';
    };

    configPath = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "${configFile}";
      description = ''
        The rendered configuration, as a store path. This is the path the units
        and `check-config` receive, and it cannot be /etc: the module renders
        that file through `environment.etc`, so it is a symlink into
        `/etc/static`, and the crate's loader refuses a symlinked config by
        design (it also refuses group- or other-writable files and requires
        root ownership, all of which a store path satisfies). The crate's
        `validate_ancestor_directories` documents the nix store case, so a store
        path is the supported shape here rather than a workaround.
      '';
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/aanbestedingen-runner";
      description = "Root lease, locks and the private gh config.";
    };

    storageDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/libvirt/images/aanbestedingen-runner";
      description = "Base image and runner tarball; group 949 so qemu can read them.";
    };

    tokenFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/aanbestedingen-runner/github-token";
      description = ''
        Root-owned, mode 0600 fine-grained token (`Administration: read and
        write`, `Actions: read`). Never declared here: it is a credential.
      '';
    };

    baseImageSha256 = lib.mkOption {
      type = lib.types.str;
      default = "6a81c37564db9b1ee84e141922625e1d7c5b389b99bb3c572e0243607d5bb4d2";
      description = ''
        Pinned hash from infra/runner-controller/config.sample.json. Provenance:
        it is the unmodified Ubuntu noble cloud image build 20260926
        (<https://cloud-images.ubuntu.com/noble/20260926/noble-server-cloudimg-amd64.img>),
        verified by downloading the 597 MiB file and hashing it, and by matching
        the publisher's own SHA256SUMS. The image is therefore reconstructible
        rather than a lost artifact.
      '';
    };

    runnerTarSha256 = lib.mkOption {
      type = lib.types.str;
      default = "af4b794c1bc41d73d40535e3fe092a39f9679cd8d965954c2aca25a05ca41d32";
      description = ''
        Pinned hash from infra/runner-controller/config.sample.json. Provenance:
        it is actions-runner-linux-x64-2.338.0.tar.gz, verified by hashing the
        downloaded release asset.
      '';
    };

    physicalInterface = lib.mkOption {
      type = lib.types.str;
      default = "enp191s0";
      description = ''
        Interface the guest's egress is allowed out of. `ip -br addr` reports the
        same name on this host as it did on Arch, so the pinned value still
        matches; a rename here would fail closed (no egress), not open.
      '';
    };

    ghUser = lib.mkOption {
      type = lib.types.str;
      default = "juan";
      description = "Account `runuser` drops to for the GitHub API calls.";
    };

    githubRepo = lib.mkOption {
      type = lib.types.str;
      default = "huaxel/tenderpad";
      description = "Repository whose queue the starter polls.";
    };

    labelMode = lib.mkOption {
      type = lib.types.enum [ "production" "validation" ];
      default = "production";
      description = ''
        `production` publishes the `aanbestedingen-ephemeral` label that `ci.yml`
        requests. `validation` publishes only a unique quarantine label, and the
        starter never boots a VM in that mode, so queued CI jobs would wait
        forever. Use `validation` only for a deliberate isolated test.
      '';
    };

    guestMemoryMiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 16384;
    };
  };

  config = lib.mkIf cfg.enable {
    # `gh_binary` reaches the controller as a string inside config.json, which
    # creates no store reference of its own. Without this, nix-gc could delete
    # the client the config names and every GitHub call would fail with ENOENT
    # long after the last switch.
    system.extraDependencies = [ cfg.ghClient ];

    # The static DAC label in the domain XML is uid/gid 949. A real account makes
    # file ownership legible (`ls -l` shows aci-qemu, not 949) and gives libvirt
    # a name to validate against.
    users.groups.aci-qemu.gid = 949;
    users.users.aci-qemu = {
      isSystemUser = true;
      uid = 949;
      group = "aci-qemu";
      description = "QEMU account for ephemeral CI runner guests";
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0700 root root -"
      "d ${cfg.stateDir}/gh-config 0700 root root -"
      "d ${cfg.stateDir}/gh-home 0700 root root -"
      "d ${cfg.storageDir} 0750 root aci-qemu -"
    ];

    # Read-only, human-readable view of the same JSON the units consume. Nothing
    # hands this path to the controller: see `configPath`.
    environment.etc."aanbestedingen-runner/config.json".source = configFile;

    systemd.services.aanbestedingen-runner = {
      description = "Aanbestedingen ephemeral CI runner controller";
      documentation = [ "https://github.com/huaxel/tenderpad" ];
      after = [ "network.target" "libvirtd.service" ];
      wants = [ "libvirtd.service" ];
      path = [ controllerPath ];

      serviceConfig = commonServiceConfig // {
        Type = "simple";
        ExecStart = "${cfg.binary} run --config ${cfg.configPath}";
        # Tears the lease down even when the run is killed mid-flight.
        ExecStopPost = "${cfg.binary} recover --config ${cfg.configPath}";
        RuntimeMaxSec = "55m";
        TimeoutStopSec = "120s";
        KillMode = "control-group";
        Restart = "no";
      };
      # No [Install]: the starter starts it, and the timer feeds the starter.
    };

    systemd.services.aanbestedingen-runner-starter = {
      description = "Aanbestedingen ephemeral CI runner queue starter";
      documentation = [ "https://github.com/huaxel/tenderpad" ];
      after = [ "network.target" ];
      path = [ controllerPath ];
      serviceConfig = commonServiceConfig // {
        Type = "oneshot";
        ExecStart = "${cfg.binary} starter --config ${cfg.configPath}";
        TimeoutSec = "120s";
      };
    };

    systemd.timers.aanbestedingen-runner-starter = {
      description = "Poll for queued CI jobs that need an ephemeral runner VM";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        # Measured from completion, so a slow check cannot fire immediately.
        OnUnitInactiveSec = "30s";
        AccuracySec = "5s";
        Unit = "aanbestedingen-runner-starter.service";
      };
    };

    systemd.services.aanbestedingen-runner-gc = {
      description = "Aanbestedingen CI runner periodic garbage collection";
      documentation = [ "https://github.com/huaxel/tenderpad" ];
      after = [ "network.target" ];
      path = [ controllerPath ];
      serviceConfig = commonServiceConfig // {
        Type = "oneshot";
        ExecStart = "${cfg.binary} gc --config ${cfg.configPath}";
        TimeoutSec = "120s";
      };
    };

    systemd.timers.aanbestedingen-runner-gc = {
      description = "Reclaim an expired or orphaned ephemeral CI runner lease";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnUnitInactiveSec = "1min";
        AccuracySec = "5s";
        Unit = "aanbestedingen-runner-gc.service";
      };
    };
  };
}
