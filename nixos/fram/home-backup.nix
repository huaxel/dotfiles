# Nightly encrypted backup of the critical fram data, ported from the
# hand-written user units that CachyOS keeps in ~/.config/systemd/user
# (framearch-restic.service, framearch-restic-prune.service,
# framearch-backup-notify@.service, and their two timers).
#
# Only the owner of the units changes: command, schedule, tag, exclude file,
# password file, and the acer mirror are the live ones, so the repository
# and the timers keep behaving exactly as they do today. `restic` is nixpkgs'
# 0.20.0, the same version Arch packages, so no newer client migrates the
# repository format behind your back.
#
# Deliberately not managed here, because they are the user's own data in the
# shared $HOME rather than configuration:
#   ~/.config/restic/framearch-restic.password
#   ~/.config/restic/framearch-excludes
#   ~/.config/backup/notify-failure.sh
#   ~/.config/backup/ntfy-url
# Home Manager reference reads them and must not take them over.
{ config, pkgs, ... }:

let
  home = config.home.homeDirectory;
  # On rasp's NVMe root, not the USB SSD: the 2026-12-19 media restaging
  # gave /mnt/wd-blue to movies/series plus the rasp rollback copy, which
  # left no room for a 238 GiB repository there. The NVMe root holds 1.7 TiB.
  repo = "sftp:rasp:/home/juan/backups/framearch-restic";
  restic = "${pkgs.restic}/bin/restic";

  # Second copy after every run: rasp's repository is rsynced to acer,
  # so a dead Pi does not take the backups with it.
  #
  # The `--delete` in that mirror is why it is a script and not a one-liner: the
  # source has been restored by hand, and a partial source would delete the packs
  # and snapshots acer still has. The script refuses to shrink the
  # destination and refuses a source repository that does not open. See
  # scripts/framearch-mirror.sh for the two refusals and their exit codes.
  # The native Blood rewrite lives at dotfiles/blood/framearch_mirror; the wrapper
  # supplies rsync/ssh/restic on PATH for its child processes.
  mirrorRepository = "${mirror}/bin/framearch-mirror";
  mirror = pkgs.writeShellApplication {
    name = "framearch-mirror";
    runtimeInputs = [ pkgs.rsync pkgs.openssh pkgs.restic ];
    text = ''
      exec ${home}/dotfiles/blood/bin/framearch-mirror "$@"
    '';
  };

  backupPaths = [
    "${home}/dotfiles"
    "${home}/projects"
    "${home}/datastore"
    "${home}/Documents"
    "${home}/.config"
    "${home}/.ssh"
    "${home}/.pi"
    "${home}/.bashrc"
    # The Atuin encryption key. It is the only thing that can decrypt the local
    # history/threads store and the server snapshots shipped to leno, and
    # nothing else in this list reaches it (~/.local is otherwise excluded).
    # A file named explicitly as a backup target is not filtered by the
    # `/home/juan/.local` line in the exclude file, checked with
    # `restic backup --dry-run` against the live repository.
    # Only the key is listed: the 5.7 GB store is rebuilt by syncing from the
    # server, which snapshots it separately, so backing it up here would only
    # add large nightly deltas.
    "${home}/.local/share/atuin/key"
  ];
in
{
  systemd.user.services.framearch-restic = {
    Unit = {
      Description = "Encrypted fram critical-data backup";
      Wants = [ "network-online.target" ];
      After = [ "network-online.target" ];
      OnFailure = [ "framearch-backup-notify@%n.service" ];
      StartLimitIntervalSec = 3600;
      StartLimitBurst = 3;
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "RESTIC_PASSWORD_FILE=${home}/.config/restic/framearch-restic.password"
      ];
      # sftp:rasp goes through Tailscale, so a machine that is asleep or
      # roaming at 02:30 fails the run outright: on 2026-12-21 the attempt died
      # with a connection timeout and that night's snapshot was missing until it
      # was re-run by hand 21 hours later. A retry turns that into a delayed
      # backup instead of none, and the unit stays oneshot so each attempt is a
      # fresh run. The default start limit (5 starts per 10 s) does not fit a
      # 15 min retry, and the notify template fires on every failure, so the cap
      # above allows three attempts an hour instead of mailing per restart.
      Restart = "on-failure";
      RestartSec = "15min";
      # The `-` prefix means a stale lock must not fail the backup.
      ExecStartPre = "-${restic} -r ${repo} unlock";
      ExecStart = "${restic} -r ${repo} backup --tag framearch-critical --exclude-file ${home}/.config/restic/framearch-excludes --exclude-caches ${builtins.concatStringsSep " " backupPaths}";
      ExecStartPost = mirrorRepository;
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };

  systemd.user.services.framearch-restic-prune = {
    Unit = {
      Description = "Prune encrypted fram backup repository";
      Wants = [ "network-online.target" ];
      After = [ "network-online.target" ];
      OnFailure = [ "framearch-backup-notify@%n.service" ];
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "RESTIC_PASSWORD_FILE=${home}/.config/restic/framearch-restic.password"
      ];
      ExecStartPre = "-${restic} -r ${repo} unlock";
      ExecStart = "${restic} -r ${repo} forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune";
      ExecStartPost = mirrorRepository;
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };

  # Template: OnFailure above instantiates it with the failed unit's own name,
  # which is also what notify-failure.sh takes as its argument.
  systemd.user.services."framearch-backup-notify@" = {
    Unit.Description = "Backup failure notification for %i";
    Service = {
      Type = "oneshot";
      ExecStart = "${home}/.config/backup/notify-failure.sh %i";
    };
  };

  systemd.user.timers.framearch-restic = {
    Unit.Description = "Daily encrypted fram backup";
    Timer = {
      OnCalendar = "*-*-* 02:30:00";
      # A laptop that was off at 02:30 still runs the backup at next boot.
      RandomizedDelaySec = "20m";
      Persistent = true;
      Unit = "framearch-restic.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.timers.framearch-restic-prune = {
    Unit.Description = "Weekly prune of the fram backup repository";
    Timer = {
      OnCalendar = "Sun *-*-* 04:00:00";
      Persistent = true;
      Unit = "framearch-restic-prune.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # Off-site mirror of the research datastore to Google Drive, separate from the
  # restic repository above: restic is the versioned backup, this is the copy
  # that is readable from anywhere. `rclone copy`, never `sync`, so a half-empty
  # local tree can never prune the remote; exclusions and the verified first run
  # are documented in the script itself.
  systemd.user.services.datastore-drive-sync = {
    Unit = {
      Description = "Mirror ~/datastore to Google Drive (copy only, no deletes)";
      Documentation = [ "file://${home}/dotfiles/scripts/datastore-sync.sh" ];
      Wants = [ "network-online.target" ];
      After = [ "network-online.target" ];
      OnFailure = [ "framearch-backup-notify@%n.service" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${home}/dotfiles/scripts/datastore-sync.sh";
      # Bandwidth- and IO-bound; never compete with a model load or a build.
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };

  systemd.user.timers.datastore-drive-sync = {
    Unit.Description = "Weekly Google Drive mirror of the datastore";
    Timer = {
      # After the 02:30 restic run and the 04:00 prune, so the two never share
      # the uplink.
      OnCalendar = "Sun *-*-* 05:30:00";
      RandomizedDelaySec = "30m";
      Persistent = true;
      Unit = "datastore-drive-sync.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
