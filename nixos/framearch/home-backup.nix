# Nightly encrypted backup of the critical framearch data, ported from the
# hand-written user units that CachyOS keeps in ~/.config/systemd/user
# (framearch-restic.service, framearch-restic-prune.service,
# framearch-backup-notify@.service, and their two timers).
#
# Only the owner of the units changes: command, schedule, tag, exclude file,
# password file, and the acerpepe mirror are the live ones, so the repository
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
  repo = "sftp:liedelpi:/mnt/wd-blue/backups/framearch-restic";
  restic = "${pkgs.restic}/bin/restic";
  ssh = "${pkgs.openssh}/bin/ssh";

  # Second copy after every run: liedelpi's repository is rsynced to acerpepe,
  # so a dead Pi does not take the backups with it.
  mirrorRepository = "${ssh} -o BatchMode=yes liedelpi rsync -a --delete /mnt/wd-blue/backups/framearch-restic/ acerpepe:/data/backups/framearch-restic/";

  backupPaths = [
    "${home}/dotfiles"
    "${home}/projects"
    "${home}/datastore"
    "${home}/Documents"
    "${home}/.config"
    "${home}/.ssh"
    "${home}/.pi"
    "${home}/.bashrc"
  ];
in
{
  systemd.user.services.framearch-restic = {
    Unit = {
      Description = "Encrypted framearch critical-data backup";
      Wants = [ "network-online.target" ];
      After = [ "network-online.target" ];
      OnFailure = [ "framearch-backup-notify@%n.service" ];
    };
    Service = {
      Type = "oneshot";
      Environment = [
        "RESTIC_PASSWORD_FILE=${home}/.config/restic/framearch-restic.password"
      ];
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
      Description = "Prune encrypted framearch backup repository";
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
    Unit.Description = "Daily encrypted framearch backup";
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
    Unit.Description = "Weekly prune of the framearch backup repository";
    Timer = {
      OnCalendar = "Sun *-*-* 04:00:00";
      Persistent = true;
      Unit = "framearch-restic-prune.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };
}
