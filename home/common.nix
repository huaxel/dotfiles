{ config, lib, pkgs, ... }:

let
  custom = import ../pkgs { inherit pkgs; };
  codexbar-cli = custom.codexbar-cli;

  # funes (agent memory) and the trufflehog it scans with. funes shells out to
  # `--no-update`, which nixpkgs' trufflehog wrapper also injects, so the
  # packaged trufflehog here dedupes it (pkgs/trufflehog.nix). Keep both from
  # the flake: `funes update` cannot replace a read-only store binary, so bump
  # pkgs/funes.nix instead. An installer copy left in ~/.local/bin shadows this
  # one on PATH (that directory wins over ~/.nix-profile/bin), and then
  # `funes update` drifts from the pin — remove such a copy, do not update it.
  funes = custom.funes;
  trufflehog-funes = custom.trufflehog;

  # atuin patched for the thread-capture pool wedge and the server's request
  # body limit; pkgs/atuin.nix explains both.
  atuin = custom.atuin;

  # browse (real-browser driver for agents) and termctrl (PTY capture and TUI
  # driving) pin upstream prebuilt npm artifacts; pkgs/browse.nix and
  # pkgs/termctrl.nix carry the version, hashes and wrapper. Both ship
  # binaries only for darwin-arm64 and linux-x64, so other systems skip them
  # instead of throwing, and both are linked into ~/.local/bin below rather
  # than installed into the profile, because Pi and OpenCode name that path.
  browse = custom.browse;
  termctrl = custom.termctrl;

  # rift (copy-on-write workspaces) comes from the same kind of prebuilt npm
  # artifact; pkgs/rift.nix pins it. It goes on PATH rather than into
  # ~/.local/bin because config/rex/dotfiles-rift resolves the executable from a
  # login shell, and no other config names a fixed path for it. The binary is
  # installed even where the filesystem cannot clone (winx is ext4): rift
  # refuses at `init` with a clear message instead of corrupting anything.
  rift = custom.rift;
in
{
  # Home Manager is the sole Unix user-configuration owner.
  # Linux profiles use the historical `juan` account; host modules may
  # override this for machines with a different local username.
  home.username = lib.mkDefault "juan";
  home.homeDirectory = lib.mkDefault (
    if pkgs.stdenv.hostPlatform.isDarwin then "/Users/juan" else "/home/juan"
  );
  home.stateVersion = "24.11";

  # Both flake inputs follow their upstream development branches (Home Manager
  # `master`, nixpkgs `nixos-unstable`), so their release *labels* drift for a
  # few weeks after every NixOS release: nixpkgs-unstable already reports the
  # upcoming release (27.05 once 26.11 shipped) while Home Manager's
  # `release.json` still names the release it is about to cut (26.11). The
  # check cannot tell that transient label lag from a genuinely mismatched
  # branch (e.g. an HM release branch with unstable nixpkgs), so the warning is
  # noise here and is disabled deliberately, not to paper over a real mismatch.
  # Revisit: drop this line once home-manager's `release.json` on master reads
  # 27.05, after which the check compares equal again.
  home.enableNixpkgsReleaseCheck = false;

  imports = [ ./nix-rust.nix ./shell-base.nix ];

  home.packages = with pkgs; [
    age
    atuin
    bun
    bat
    btop
    fd
    fzf
    gh
    git
    delta
    git-lfs
    # Referenced by `just check-secret-history` and the pre-commit staged scan;
    # both silently skip the scan when it is missing.
    gitleaks
    # make: project-atom's pre-push hook runs `make check`, and without it a
    # code push dies with "env: 'make': No such file or directory".
    gnumake
    jq
    # Runs OmniWM's Luau config checks (`just check-macos`) on every host and
    # lets `luau` be used interactively without entering the CI dev shell.
    luau
    neovim
    # openssl CLI: qlix's scripts/check-project.sh refuses to run without it,
    # because its loopback mutual TLS tests mint certificates with it.
    openssl
    ripgrep
    sops
    deno
    nodejs_26
    # duckdb + defusedxml: Tenderpad's `just all-check` runs python3 from PATH
    # (CI pins duckdb 1.5.5). PyPI's duckdb wheel cannot load libstdc++ under
    # nix python, so the packages must come from nixpkgs.
    (python313.withPackages (ps: [
      ps.duckdb
      ps.defusedxml
      # PyYAML: `just check-skills` and `just check-secrets-structure` refuse to
      # run without it, so the gate could only pass inside `nix develop .#ci`.
      # Both are static YAML checks, so the profile copy makes `just ci` work
      # from an ordinary shell too; the devShell stays the pinned reference.
      ps.pyyaml
    ]))
    go
    # rustc/cargo: home/nix-rust.nix (off where rustup owns the toolchain).
    pnpm
    shellcheck
    taplo
    tree
    uv
    zoxide
  ]
  # codexbar-cli is pinned to a prebuilt Linux release (see
  # pkgs/codexbar-cli.nix for the version pin and the libexec layout the
  # binary needs); there is no darwin prebuilt wired up here.
  ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ codexbar-cli ]
  # Tenderpad's pre-push gate links through cc/c++ and prefers lld. NixOS puts
  # no C compiler on the default PATH, so an ordinary `git push` stopped at
  # gate-linker unless the shell entered `nix shell nixpkgs#gcc ...`. Keep the
  # wrapped compiler and linker in the profile so pushes work from a plain shell.
  # gcc wins the shared binutils names so the profile has one ar/ld/nm set while
  # llvmPackages.bintools still supplies the wrapped ld.lld.
  ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ (lib.hiPrio gcc) llvmPackages.bintools ]
  # rift is packaged from its npm tarball, which carries darwin-arm64,
  # darwin-x64, linux-x64 and a Windows build that no profile here uses. Ask the
  # derivation which platforms it covers rather than repeating the list: rasp
  # is aarch64-linux, so it stays without rift instead of failing to evaluate,
  # and a new prebuild upstream needs no edit in this file.
  ++ lib.optionals (lib.meta.availableOn pkgs.stdenv.hostPlatform rift) [ rift ]
  # funes and its scanner ship darwin assets too, and both were built and run
  # on maca (funes' installCheck runs `funes --version` there), so every
  # Unix profile gets them. pkgs/funes.nix keeps autoPatchelf to Linux.
  ++ [ funes trufflehog-funes ];

  programs.git = {
    enable = true;
    lfs.enable = !pkgs.stdenv.hostPlatform.isDarwin;
    settings = {
      user = {
        name = "Juan Benjumea";
        email = "benjumeamoreno@gmail.com";
      };
      credential.helper = if pkgs.stdenv.hostPlatform.isDarwin then "osxkeychain" else "cache";
      fetch = {
        fsckObjects = true;
        prune = true;
      };
      transfer.fsckObjects = true;
      pack.threads = 0;
      http.postBuffer = 524288000;
      init.defaultBranch = "main";
      core = {
        excludesfile = "~/.gitignore_global";
        pager = "delta";
        autocrlf = "input";
        # Git fsmonitor can exhaust the host's inotify instance limit when
        # many worktrees/processes are active.
        fsmonitor = false;
      };
      interactive.diffFilter = "delta --color-only";
      delta = {
        navigate = true;
        light = false;
        side-by-side = false;
        line-numbers = true;
        hyperlinks = true;
        hyperlinks-commit-link-format = true;
      };
      merge.conflictstyle = "diff3";
      diff = {
        colorMoved = "default";
        colorMovedWS = "allow-indentation-change";
      };
      filter."strip-pi-machine-config" = {
        # cwd-independent path: git resolves relative filter commands against
        # the invoking directory, not the repo root. Use `git rev-parse` so
        # the filter works from any cwd on any machine.
        clean = "node \"$(git rev-parse --show-toplevel)/scripts/strip-pi-machine-config.mjs\"";
        # smudge takes the committed (machine-stripped) blob on stdin and
        # re-applies pi/agent/settings.local.json, so a pull, rebase, stash
        # apply or checkout cannot drop the machine-local entries. `|| cat`
        # passes the blob through when the script or overlay is absent (a
        # fresh clone checks settings.json out before scripts/ exists).
        smudge = "node \"$(git rev-parse --show-toplevel)/scripts/pi-settings-merge.mjs\" --smudge 2>/dev/null || cat";
        required = true;
      };
      push.autoSetupRemote = true;
      pull.rebase = true;
      rebase.autoStash = true;
      alias = {
        lg = "log --color --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit";
        st = "status -sb";
        co = "checkout";
        br = "branch";
        ci = "commit";
        undo = "reset --soft HEAD~1";
        amend = "commit --amend --no-edit";
        rbc = "rebase --continue --no-edit";
        unstage = "reset HEAD --";
        last = "log -1 HEAD --stat";
      };
    };
  };

  # ~/.local/bin holds the repo launchers (pi, qmd, codex, project-todo,
  # web-search, eventlog). Nushell's env.nu prepends it, but POSIX login shells
  # only see what Home Manager exports here, and none of those launchers
  # resolved in a plain `bash -lc` without this entry.
  home.sessionPath = [
    "${config.home.homeDirectory}/.nix-profile/bin"
    "${config.home.homeDirectory}/.local/bin"
  ];

  # Home Manager exports sessionPath through hm-session-vars.sh. Bash reads it
  # from /etc/static/bashrc, Nushell mirrors it in env.nu, but zsh reads
  # neither, so a `zsh -l` had no ~/.local/bin and pi, nexus and qmd did not
  # resolve there. zsh login shells read ~/.zprofile, which nothing else owns.
  # The script guards itself with __HM_SESS_VARS_SOURCED.
  home.file.".zprofile".text = ''
    for session_vars in \
      "$HOME/.nix-profile/etc/profile.d/hm-session-vars.sh" \
      "/etc/profiles/per-user/$USER/etc/profile.d/hm-session-vars.sh"
    do
      if [ -r "$session_vars" ]; then
        . "$session_vars"
        break
      fi
    done
  '';

  home.sessionVariables = {
    PI_CODING_AGENT_DIR = "${config.home.homeDirectory}/dotfiles/pi/agent";
    PI_CODING_AGENT_SESSION_DIR = "${config.home.homeDirectory}/dotfiles/pi/agent/sessions";
    LANG = "en_US.UTF-8";
    EDITOR = "nvim";
    VISUAL = "nvim";
    PAGER = "less";
    QLIK_CONNECTION = "work";
    # /tmp is a 32G RAM-backed tmpfs on fram, and the agent/test scratch that
    # lands there (draft-harness report dirs, pytest roots, CI-32 disposable
    # worktrees, Chromium profiles, Node's compile cache) reaches tens of GB, so a
    # full /tmp is a full RAM disk: vitest dies with ENOSPC before a test loads and
    # builds fail mid-write. Measured 2026-11-30 at 100% full / 149MB free.
    #
    # Pointing TMPDIR at disk avoids the RAM-disk capacity limit for tools
    # that honor it. The user janitor reports old scratch candidates without
    # deleting them; directory age does not establish that a run is finished.
    TMPDIR = "${config.home.homeDirectory}/.cache/tmpdir";
    # The OpenDesign router's /v1/models under-reports vision: measured 2026-12-20
    # with a two-colour image, four models it labels text-only read it correctly
    # while two answered "cannot-see" with and without one. Pi drops image blocks
    # for a model declared text-only, so these four are named explicitly; add an id
    # only after checking it yourself.
    OPENDESIGN_VISION_MODELS = "glm-5.4 deepseek-v4-flash deepseek-v4.1-flash-eco deepseek-v4.1-flash-eco-1214";
  };

  # TMPDIR must exist before the first tool that honours it writes there.
  home.file.".cache/tmpdir/.keep".text = "";

  # Shells get TMPDIR from home.sessionVariables; systemd user units (timers,
  # services) read environment.d instead, so set it there too or a unit-launched
  # build/test silently goes back to the RAM-backed /tmp.
  systemd.user.sessionVariables = {
    TMPDIR = "${config.home.homeDirectory}/.cache/tmpdir";
  };

  # Atuin's shell integration starts the daemon on the first shell and never
  # restarts a crashed one, so capture dies silently until a terminal opens. On
  # Linux systemd owns it instead. The socket is $TMPDIR/atuin-<uid>/atuin.sock,
  # so TMPDIR is pinned here: a unit without it would serve /tmp/atuin-<uid> and
  # the shell-started daemon would become a second instance writing the same
  # SQLite files. ExecStartPre retires a daemon a shell started earlier, which
  # also keeps the takeover idempotent. macOS keeps `[daemon] autostart` (no
  # systemd there), and the startup lock makes that overlap harmless.
  systemd.user.services.atuin-daemon = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    Unit.Description = "Atuin daemon (sync, output capture, Atuin Threads)";
    Service = {
      Type = "simple";
      ExecStart = "${atuin}/bin/atuin daemon start";
      ExecStartPre = "-${atuin}/bin/atuin daemon stop";
      Environment = [ "TMPDIR=${config.home.homeDirectory}/.cache/tmpdir" ];
      Restart = "always";
      RestartSec = 10;
      # Threads capture made this daemon grow to a 5.5 GiB peak during
      # ai-session sync/backfill (Dec 2026), which put it at the top of
      # earlyoom's list whenever the box was under gate memory pressure.
      # Cap it so a spike kills only this unit, not the desktop's headroom.
      MemoryHigh = "1536M";
      MemoryMax = "3G";
    };
    Install.WantedBy = [ "default.target" ];
  };

  programs.home-manager.enable = true;

  # Bash is the login shell on the Linux hosts (and the shell sshd runs for
  # remote commands). Hand off to Nushell only for interactive shells with a
  # terminal so non-TTY SSH (Codex, automation) keeps a working Bash instead of
  # hitting Nushell's REPL error. Maca no longer needs the handoff: `chsh -s nu`
  # stuck there, and Rex reads the login shell to restore panes, so an
  # interactive-bash-only `exec nu` must not be in the path (see
  # config/rex/README.md).
  # Machine-local secrets and host-only overrides stay in ~/.bashrc.local.
  programs.bash = {
    enable = true;
    bashrcExtra = ''
      # GUI terminals can start non-login Bash with no Nix profile in PATH.
      # Initialize it here rather than relying on ~/.profile having run.
      if [[ $- == *i* ]]; then
        case ":$PATH:" in
          *":$HOME/.nix-profile/bin:"*) ;;
          *) export PATH="$HOME/.nix-profile/bin:$PATH" ;;
        esac
        ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
        if [[ -t 0 ]] && command -v nu >/dev/null 2>&1; then
          exec nu
        fi
        ''}
      fi
      [[ -f ~/.bashrc.local ]] && source ~/.bashrc.local
    '';
  };

  # Shared Unix configuration paths.
  # Shared Atuin client config. The sync server lives on fram
  # (nixos/fram/atuin-server.nix); the per-machine encryption key under
  # ~/.local/share/atuin/key is machine state and is never managed here.
  home.file.".config/atuin/config.toml".source = ../config/atuin/config.toml;
  home.file.".config/nushell/config.nu".source = ../config/nushell/config.nu;
  home.file.".config/nushell/env.nu".source = ../config/nushell/env.nu;
  home.file.".config/nushell/login.nu".source = ../config/nushell/login.nu;
  # Shared non-secret shell defaults (LLAMA_*, MEMORYFIELD_*, LANG, EDITOR, ...).
  # Nushell reads this file directly. Host modules must not repeat these
  # defaults in sessionVariables — edit the file instead.
  home.file.".config/environment.d/10-dotfiles.conf".source = ../config/environment.d/10-dotfiles.conf;
  # Nushell uses ~/Library/Application Support/nushell on macOS unless it is
  # started with --config-home. Keep that native location in sync with the
  # XDG-style path above so Terminal-launched Nushell loads these dotfiles.
  home.file."Library/Application Support/nushell/config.nu" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    source = ../config/nushell/config.nu;
  };
  home.file."Library/Application Support/nushell/env.nu" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    source = ../config/nushell/env.nu;
  };
  home.file."Library/Application Support/nushell/login.nu" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    source = ../config/nushell/login.nu;
  };
  home.file.".npmrc".source =
    config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/dotfiles/npmrc";
  home.file.".gitignore_global".source = ../gitignore_global;
  home.file.".local/bin/web-search".source = ../bin/web-search;
  # Share Pi's managed Git package; don't require a second development checkout.
  home.file.".local/bin/project-todo".source = let
    agentDir = "${config.home.homeDirectory}/dotfiles/pi/agent";
    launcher = pkgs.writeShellScriptBin "project-todo" ''
      agent_dir="''${PI_CODING_AGENT_DIR:-${agentDir}}"
      cli="$agent_dir/git/github.com/huaxel/pi-todos/project-todo/cli.mts"
      if [ ! -f "$cli" ]; then
        printf '%s\n' 'project-todo: Pi package not synced; run pi update --extensions first.' >&2
        exit 1
      fi
      exec ${pkgs.nodejs_26}/bin/node "$cli" "$@"
    '';
  in "${launcher}/bin/project-todo";
  home.file.".local/bin/rbnb-authorize-key".source = ../bin/rbnb-authorize-key;
  # Node uses the host loader for qmd's host-built native addons; Nix Bun does not.
  home.file.".local/bin/qmd" = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
    source = config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/dotfiles/bin/qmd";
  };
  home.file.".ssh/config".source = ../ssh_config;
  home.file.".config/nvim".source = ../config/nvim;

  # One shared instruction source, using each harness's actual global entrypoint.
  # Keep collision checks enabled; normal `nix-switch` backs up differing files.
  home.file.".codex/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/AGENTS.md";
  home.file.".claude/CLAUDE.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/AGENTS.md";
  # Harnesses discover shared skills through ~/.agents/skills; Claude Code reads
  # only ~/.claude/skills. Keep both populated with per-skill links into the
  # catalog, adding missing links without replacing harness-installed or local
  # entries. The shared root must be a directory rather than one link to the
  # checkout so an install lands beside the catalog, not inside Git.
  home.activation.skillLinks = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    checkout="${config.home.homeDirectory}/dotfiles"
    skills_source="$checkout/skills"
    run env PATH="${lib.makeBinPath [ pkgs.git ]}:$PATH" \
      ${pkgs.python3}/bin/python3 "$checkout/scripts/skill_bundle.py" hydrate --checkout "$checkout"

    link_missing_skills() {
      local skills_target="$1"
      local skill_file skill_name skill_source target
      find "$skills_source" -mindepth 2 -maxdepth 2 -type f -name SKILL.md -print | sort | while IFS= read -r skill_file; do
        skill_name="$(basename "$(dirname "$skill_file")")"
        skill_source="$(dirname "$skill_file")"
        target="$skills_target/$skill_name"
        if [[ -e "$target" || -L "$target" ]]; then
          # Keep existing entries (including plugin/local overrides) untouched.
          continue
        fi
        ln -s -- "$skill_source" "$target"
      done
    }

    agents_skills="${config.home.homeDirectory}/.agents/skills"
    if [ -L "$agents_skills" ]; then
      existing_target="$(readlink "$agents_skills")"
      if [ "$existing_target" = "$skills_source" ] || [ ! -e "$agents_skills" ]; then
        rm "$agents_skills"
      else
        echo "warning: leaving $agents_skills alone: it links to $existing_target" >&2
      fi
    fi
    if [ ! -L "$agents_skills" ]; then
      mkdir -p "$agents_skills"
      for skill_source in "$skills_source"/*; do
        [ -d "$skill_source" ] || continue
        target="$agents_skills/$(basename "$skill_source")"
        if [[ -e "$target" || -L "$target" ]]; then
          # Keep harness-installed entries and local overrides untouched.
          continue
        fi
        ln -s -- "$skill_source" "$target"
      done
    fi

    claude_skills="${config.home.homeDirectory}/.claude/skills"
    mkdir -p "$claude_skills"
    link_missing_skills "$claude_skills"
  '';
  home.file.".pi/agent/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/AGENTS.md";
  home.file.".pi/agent/APPEND_SYSTEM.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/APPEND_SYSTEM.md";
  # Pi Roam reads its agents' files and machine configuration from ~/.config/pi;
  # mirror the TUI's shared instructions, model overrides and mcp.json there.
  # Pi Roam expands neither ~ nor variables in mcp.json command paths, so render
  # absolute paths from the single tracked TUI mcp.json.
  home.file.".config/pi/AGENTS.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/AGENTS.md";
  home.file.".config/pi/prompts/go-on.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/go-on.md";
  home.file.".config/pi/prompts/usage.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/usage.md";
  home.file.".config/pi/prompts/go-on-mode.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/go-on-mode.md";
  home.file.".config/pi/prompts/blended.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/blended.md";
  home.file.".config/pi/prompts/context.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/context.md";
  home.file.".config/pi/prompts/context-gauge.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/context-gauge.md";
  home.file.".config/pi/prompts/memory-summary.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/memory-summary.md";
  home.file.".config/pi/prompts/handoff.md".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/prompts/handoff.md";
  home.file.".config/pi/server/default/models.json".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/pi/agent/models.json";
  home.file.".config/pi/mcp.json".text =
    builtins.replaceStrings
      [ "~/.local/bin/" ]
      [ "${config.home.homeDirectory}/.local/bin/" ]
      (builtins.readFile ../pi/agent/mcp.json);
  # Preserve launcher collisions via the normal nix-switch backup workflow.
  home.file.".local/bin/pi".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/dotfiles/bin/pi";
  # Pi searches transcripts for memory citations, and APPEND_SYSTEM.md tells
  # every agent to call this by bare name. Pi's own discovery dir
  # ($PI_CODING_AGENT_DIR/bin) is gitignored and holds only what Pi downloads
  # plus hand-made links, so a fresh host had no `eventlog` at all.
  home.file.".local/bin/eventlog".source = config.lib.file.mkOutOfStoreSymlink
    "${config.home.homeDirectory}/dotfiles/pi/agent/scripts/eventlog";
  # Retires branches already landed on the base after agent work (dry run by
  # default); the worktrees and branch-and-release skills call it by bare name.
  home.file.".local/bin/git-sweep".source = config.lib.file.mkOutOfStoreSymlink
    "${config.home.homeDirectory}/dotfiles/bin/git-sweep";
  # Drafts (and by default makes) a git commit message from the staged diff
  # with the local llama.cpp router; e2b is fast, --model 26b is better.
  home.file.".local/bin/ai-commit".source = config.lib.file.mkOutOfStoreSymlink
    "${config.home.homeDirectory}/dotfiles/bin/ai-commit";
  # Codex's shared daemon prevents Rexume from identifying the pane's agent.
  # The launcher changes only Rex terminals and defaults to the Nix-owned
  # Codex binary in ~/.nix-profile.
  home.file.".local/bin/codex" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
    source = config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/dotfiles/bin/codex-rex";
  };
  # Agent browser and terminal drivers. Pi's mcp.json and OpenCode's config
  # both name ~/.local/bin/browse, so both live there like the other agent
  # launchers; an installer copy at the same path is backed up by nix-switch.
  # Only darwin-arm64 and linux-x64 have prebuilt binaries (see the pkgs
  # files), so other systems get neither.
  home.file.".local/bin/browse" = lib.mkIf
    (builtins.elem pkgs.stdenv.hostPlatform.system [ "aarch64-darwin" "x86_64-linux" ])
    { source = "${browse}/bin/browse"; };
  home.file.".local/bin/termctrl" = lib.mkIf
    (builtins.elem pkgs.stdenv.hostPlatform.system [ "aarch64-darwin" "x86_64-linux" ])
    { source = "${termctrl}/bin/termctrl"; };

  # The owned launcher selects the canonical profile when unset. Clients
  # bypassing it still get this settings alias, not a complete profile mirror.
  # The git clean filter strips machine-local settings written through the link.
  # auth.json remains unmanaged, gitignored, and created by the user's login.
  home.file.".pi/agent/settings.json".source =
    config.lib.file.mkOutOfStoreSymlink
      "${config.home.homeDirectory}/dotfiles/pi/agent/settings.json";
  home.file.".config/zed/keymap.json".source = ../config/zed/keymap.json;
  # btop rewrites its config and stores logs beside it. Keep the tracked
  # defaults as a seed, but materialize them into writable user state instead
  # of linking ~/.config/btop into the immutable Nix store.
  home.activation.mutableBtopConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    btop_dir="${config.home.homeDirectory}/.config/btop"
    if [ -L "$btop_dir" ]; then
      rm "$btop_dir"
    fi
    mkdir -p "$btop_dir"
    if [ ! -e "$btop_dir/btop.conf" ]; then
      cp ${../config/btop/btop.conf} "$btop_dir/btop.conf"
      chmod u+w "$btop_dir/btop.conf"
    fi
  '';

  home.file.".config/bat".source = ../config/bat;
  home.file.".config/icons.sh".source = ../config/icons.sh;
  home.file.".config/markdownlint/.markdownlint-cli2.yaml".source = ../config/markdownlint/.markdownlint-cli2.yaml;

  sops = {
    age.keyFile = "${config.home.homeDirectory}/.config/sops/age/keys.txt";
    secrets = {
      environment = {
        format = "binary";
        sopsFile = ../secrets/environment.d.enc;
        path = "${config.home.homeDirectory}/.config/environment.d/99-environment.conf";
        mode = "0600";
      };
      "pi-quota-sessions" = {
        format = "binary";
        sopsFile = ../secrets/pi-quota-sessions.json.enc;
        path = "${config.home.homeDirectory}/dotfiles/pi/agent/quota-sessions.json";
        mode = "0600";
      };
    };
  };
}
