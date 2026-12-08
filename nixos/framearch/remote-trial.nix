# Remote-trial safety net.
#
# This machine is normally reached over Tailscale, with no physical access to
# the firmware menu. Booting NixOS for the first time therefore has one failure
# mode that cannot be recovered in band: the system comes up but nothing gets
# back on the tailnet, so the operator cannot log in, cannot pick "CachyOS" in
# GRUB, and the box keeps booting the same broken generation.
#
# The watchdog below bounds that. It runs once per boot, waits up to
# `graceMinutes` for *any* inbound SSH connection or any session systemd marks
# Remote=yes, and if none appears it asks the firmware to boot the other system
# once (`efibootmgr --bootnext`) and reboots. The boot order is untouched, so
# the following boot returns to NixOS: a fallback, not a migration reversal.
#
# Two conditions gate the fallback, and the second one matters now that the
# trial has succeeded. Falling back needs BOTH no session AND an unreachable
# host: no tailnet IPv4 address, or nothing listening on 22. Armed on "nobody
# connected" alone, an unattended reboot — or simply being away from the
# keyboard — would hand the machine to the other system, whose `$HOME` now
# belongs to NixOS. A host that has its tailnet address and sshd listening is
# reachable, so there is nothing to recover from and it stays put.
#
# It arms on every boot on purpose. Setting `enable = false` is the end state
# once the other system is gone.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.framearchRemoteTrial;

  # Kept deliberately dependency-light: this must work on a system where almost
  # everything else is broken, so it uses coreutils, iproute2 (ss), util-linux
  # (loginctl via systemd) and efibootmgr only.
  watchdog = pkgs.writeShellScript "framearch-remote-trial" ''
    set -u

    GRACE_MIN="${toString cfg.graceMinutes}"
    FALLBACK_LABEL="${cfg.fallbackLabel}"
    MODE="''${1:-wait}"

    # Absolute paths on purpose: a systemd unit's PATH is minimal, and a bare
    # `awk`/`grep` here failed with "command not found" in the VM test, which
    # turned the firmware lookup into an empty result and made the fallback
    # quietly decline to fire. That is the one failure this unit exists to
    # prevent, so nothing in it may depend on PATH.
    AWK="${pkgs.gawk}/bin/awk"
    GREP="${pkgs.gnugrep}/bin/grep"

    # Evidence that the machine is reachable: an established inbound SSH
    # connection, or a session systemd itself knows came from the network.
    # The second test is what catches an SSH session that exists but whose
    # socket ss cannot attribute.
    # The host side of reachability: a tailnet address plus sshd listening. This
    # is what separates "nobody is connected right now" from "nobody can connect
    # at all", and only the second is worth rebooting for.
    reachable() {
      local ip
      ip="$(${pkgs.tailscale}/bin/tailscale ip -4 2>/dev/null | ${pkgs.coreutils}/bin/head -n1)"
      [ -n "$ip" ] || return 1
      ${pkgs.iproute2}/bin/ss -Hltn 'sport = :22' 2>/dev/null | "$GREP" -q .
    }

    remote_session() {
      # Testing hook: lets the operator (and the VM test) ask what would happen
      # while they are, by definition, connected.
      [ "''${FRAMEARCH_TRIAL_IGNORE_SESSIONS:-0}" = 1 ] && return 1
      if ${pkgs.iproute2}/bin/ss -Htn state established '( sport = :22 )' 2>/dev/null \
        | "$GREP" -q .; then
        return 0
      fi
      local s
      for s in $(${pkgs.systemd}/bin/loginctl list-sessions --no-legend 2>/dev/null | "$AWK" '{print $1}'); do
        if ${pkgs.systemd}/bin/loginctl show-session "$s" -p Remote 2>/dev/null | "$GREP" -qx 'Remote=yes'; then
          return 0
        fi
      done
      return 1
    }

    # Firmware entry number for the label, looked up instead of hardcoded: the
    # firmware renumbers entries and a stale number would target the wrong OS.
    fallback_bootnum() {
      ${pkgs.efibootmgr}/bin/efibootmgr 2>/dev/null \
        | "$AWK" -v label="$FALLBACK_LABEL" '
            $1 ~ /^Boot[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]\*?$/ && index($0, label) {
              sub(/^Boot/, "", $1); sub(/\*$/, "", $1); print $1; exit
            }'
    }

    decide() {
      if remote_session; then
        echo "decision=none reason=remote-session"
      elif reachable; then
        echo "decision=none reason=reachable"
      else
        local num
        num="$(fallback_bootnum)"
        echo "decision=fallback label=$FALLBACK_LABEL bootnum=''${num:-absent}"
      fi
    }

    case "$MODE" in
      --dry-run|dry-run)
        decide
        exit 0
        ;;
      wait) ;;
      *)
        echo "usage: $0 [--dry-run]" >&2
        exit 2
        ;;
    esac

    echo "waiting up to ''${GRACE_MIN}min for a reachable host or a remote session"
    waited=0
    limit=$(( GRACE_MIN * 60 ))
    while [ "$waited" -lt "$limit" ]; do
      if remote_session; then
        echo "remote session detected after ''${waited}s: keeping NixOS booted"
        exit 0
      fi
      if reachable; then
        echo "host reachable after ''${waited}s (tailnet address and sshd): keeping NixOS booted"
        exit 0
      fi
      sleep 5
      waited=$(( waited + 5 ))
    done

    num="$(fallback_bootnum)"
    if [ -z "$num" ]; then
      echo "no firmware entry labelled '$FALLBACK_LABEL': cannot fall back automatically" >&2
      echo "leaving the system in NixOS; recover with physical access if unreachable" >&2
      exit 1
    fi

    echo "no remote session after ''${GRACE_MIN}min: setting BootNext=$num ($FALLBACK_LABEL) and rebooting"
    ${pkgs.efibootmgr}/bin/efibootmgr --bootnext "$num" \
      || { echo "efibootmgr refused to set BootNext" >&2; exit 1; }
    ${pkgs.systemd}/bin/systemctl reboot
  '';

  # writeShellScript is a single file, and a plain file cannot be merged into
  # the system environment, so give it the usual bin/ layout.
  watchdogPackage = pkgs.runCommand "nixos-remote-trial" {
    meta.mainProgram = "nixos-remote-trial";
    meta.description = "Report or apply the framearch remote-trial fallback";
  } ''
    install -Dm755 ${watchdog} $out/bin/nixos-remote-trial
  '';
in
{
  options.services.framearchRemoteTrial = {
    enable = lib.mkEnableOption ''
      a one-shot fallback to the other firmware entry when no remote session
      appears after boot (for a machine reachable only over SSH)
    '';

    graceMinutes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10;
      description = ''
        How long to wait for a remote session, or for the host to become
        reachable (tailnet address plus sshd), before rebooting into
        `fallbackLabel`. Long enough for a slow boot, short enough that a failed
        boot costs minutes rather than requiring physical access.
      '';
    };

    fallbackLabel = lib.mkOption {
      type = lib.types.str;
      default = "cachyos";
      description = ''
        Firmware boot entry label to fall back to. Resolved through
        `efibootmgr` at run time, never hardcoded by number.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Started from a timer, not from multi-user.target. A oneshot that waits
    # for its grace period is a job in the boot transaction: attached to the
    # target it would hold back every unit ordered After=multi-user.target and
    # keep `systemctl is-system-running` at "starting" until it finished. The
    # timer reaches the machine outside that transaction, and 60s of uptime are
    # enough for sshd and tailscaled to be listening.
    systemd.services.framearch-remote-trial = {
      description = "Fall back to the other boot entry if no remote session appears";
      wants = [ "network-online.target" ];
      after = [ "network-online.target" "sshd.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${watchdog} wait";
      };
    };

    systemd.timers.framearch-remote-trial = {
      description = "Start the remote-trial fallback watchdog at boot";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1min";
        Unit = "framearch-remote-trial.service";
      };
    };

    # For the operator: `nixos-remote-trial --dry-run` reports what the watchdog
    # would do right now without rebooting anything.
    environment.systemPackages = [ watchdogPackage ];
  };
}
