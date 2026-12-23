# Nushell interactive configuration

# Keep startup quiet and use the same editing style as Fish.
$env.config.show_banner = false
$env.config.edit_mode = "vi"
$env.config.history.file_format = "sqlite"
$env.config.history.max_size = 100_000
$env.config.history.isolation = false

# Nushell derives the default history path from `$nu.data-dir`, which - like
# `$nu.cache-dir` - is fixed from the environment the process inherits. A shell
# spawned by Finder or Rex therefore wrote
# `~/Library/Application Support/nushell/history.sqlite3` while one spawned from
# a configured shell wrote `~/.config/nushell/history.sqlite3`, so history
# search only ever saw half of what was typed. Pin one file for every launch
# path; setup-nushell.sh creates its directory.
let history_file = ($env.HOME | path join ".local" "share" "nushell" "history.sqlite3")
let history_keys = ($env.config.history? | default {} | columns)
if (($history_file | path dirname) | path exists) {
    # Nushell 0.116 renamed the option from history.file to history.path; set
    # whichever this version knows so an older host (e.g. an offline WSL box)
    # does not fail with "Unknown config option".
    if ($history_keys | any {|key| $key == "path"}) {
        $env.config.history.path = $history_file
    } else if ($history_keys | any {|key| $key == "file"}) {
        $env.config.history.file = $history_file
    }
}
$env.config.completions.case_sensitive = false

# Keep Nushell's structured output and syntax colors aligned with Ghostty's
# TokyoNight palette instead of relying on terminal-specific ANSI mappings.
let tn_fg = "#c0caf5"
let tn_muted = "#565f89"
let tn_blue = "#7aa2f7"
let tn_purple = "#bb9af7"
let tn_cyan = "#7dcfff"
let tn_green = "#9ece6a"
let tn_yellow = "#e0af68"
let tn_red = "#f7768e"
let tn_colors = {
    separator: $tn_muted
    leading_trailing_space_bg: {bg: "#414868"}
    header: {fg: $tn_cyan attr: b}
    datetime: $tn_purple
    filesize: $tn_cyan
    row_index: {fg: $tn_muted attr: b}
    bool: $tn_cyan
    int: {fg: $tn_purple attr: b}
    duration: $tn_yellow
    range: {fg: $tn_yellow attr: b}
    float: {fg: $tn_purple attr: b}
    string: $tn_green
    nothing: $tn_muted
    binary: $tn_cyan
    cell-path: $tn_blue
    hints: $tn_muted
    shape_block: {fg: $tn_blue attr: b}
    shape_bool: $tn_cyan
    shape_custom: {fg: $tn_purple attr: b}
    shape_external: $tn_cyan
    shape_externalarg: {fg: $tn_green attr: b}
    shape_filepath: $tn_blue
    shape_flag: {fg: $tn_blue attr: b}
    shape_float: {fg: $tn_purple attr: b}
    shape_garbage: {fg: $tn_fg bg: $tn_red attr: b}
    shape_globpattern: {fg: $tn_blue attr: b}
    shape_int: {fg: $tn_purple attr: b}
    shape_internalcall: {fg: $tn_cyan attr: b}
    shape_keyword: {fg: $tn_purple attr: b}
    shape_literal: $tn_blue
    shape_list: {fg: $tn_cyan attr: b}
    shape_matching_brackets: {fg: $tn_cyan attr: u}
    shape_nothing: $tn_muted
    shape_operator: $tn_yellow
    shape_pipe: {fg: $tn_purple attr: b}
    shape_range: {fg: $tn_yellow attr: b}
    shape_record: {fg: $tn_cyan attr: b}
    shape_signature: {fg: $tn_green attr: b}
    shape_string: $tn_green
    shape_string_interpolation: {fg: $tn_cyan attr: b}
    shape_table: {fg: $tn_blue attr: b}
    shape_variable: $tn_purple
    shape_vardecl: $tn_purple
    shape_external_resolved: {fg: $tn_yellow attr: b}
    shape_raw_string: $tn_purple
    shape_match_pattern: $tn_green
    search_result: {fg: $tn_fg bg: $tn_red}
}
$env.config.color_config = ($env.config.color_config | merge $tn_colors)

# Nushell needs generated files for shell integrations. They live outside the
# repository so each machine can use its installed tool versions. Run
# `just nushell-setup` (or scripts/setup-nushell.sh) after installing or
# upgrading these tools.
const starship_init = ($nu.cache-dir | path join "starship.nu")
const zoxide_init = ($nu.cache-dir | path join "zoxide.nu")
const fzf_init = ($nu.cache-dir | path join "fzf.nu")
const atuin_init = ($nu.cache-dir | path join "atuin.nu")

const starship_source = (if ($starship_init | path exists) { $starship_init } else { null })
const zoxide_source = (if ($zoxide_init | path exists) { $zoxide_init } else { null })
const fzf_source = (if ($fzf_init | path exists) { $fzf_init } else { null })
const atuin_source = (if ($atuin_init | path exists) { $atuin_init } else { null })

source $zoxide_source
source $fzf_source

# Atuin replaces the Ctrl-R history search with its own and installs
# pre_execution/pre_prompt hooks. Enabled by default; opt out with:
#   $env.DOTFILES_NU_ATUIN = '0'
if ($env.DOTFILES_NU_ATUIN? | default '1') != '0' and $atuin_source != null {
    source $atuin_source
}

# Nushell scopes commands defined by a `source` inside a block to that block.
# Atuin's Ctrl-R keybinding executes `_atuin_search` later at top level, so
# keep that command visible there; the sourced init still supplies hooks and
# keybindings.
def _atuin_search [_token: string, ...flags: string] {
    with-env { ATUIN_QUERY: (commandline), ATUIN_SHELL: nu } {
        run-external atuin search ...$flags "--interactive" | str trim
    }
}

# Prompt: native by default. starship renders by spawning a process on every
# prompt (~80-100 ms here); the closure below reads .git/HEAD instead and costs
# a couple of milliseconds. Opt back into starship with
#   $env.DOTFILES_NU_STARSHIP = '1'
# Reads the branch from .git/HEAD without running git: a process spawn per
# prompt is exactly the cost the native prompt exists to avoid. Walks up to the
# repository root, understands a .git *file* (worktree or submodule), and falls
# back to a short SHA when HEAD is detached. Defined at top level because a
# `def` inside an `if` block would be scoped to that block.
def git-branch [] {
    let start = ($env.PWD | into string)
    let ancestors = (0..39 | reduce --fold [$start] {|i, acc|
        let here = ($acc | last)
        $acc ++ [($here | path dirname)]
    })
    let found = ($ancestors
        | each {|d| $d | path join '.git' }
        | where {|p| let k = ($p | path type | default ''); $k == 'dir' or $k == 'file' }
        | first 1)
    if ($found | is-empty) { return null }
    let candidate = ($found | get 0)
    let kind = ($candidate | path type | default '')
    let gitdir = (if $kind == 'dir' {
        $candidate
    } else {
        let pointer = (open --raw $candidate | str trim)
        if not ($pointer | str starts-with 'gitdir:') { return null }
        let t = ($pointer | str substring 7.. | str trim)
        if ($t =~ '^([A-Za-z]:[\\/]|/)') { $t } else { ($candidate | path dirname | path join $t) }
    })
    let head = ($gitdir | path join 'HEAD')
    if not ($head | path exists) { return null }
    let line = (open --raw $head | str trim)
    if ($line | str starts-with 'ref: refs/heads/') { return ($line | str substring 16..) }
    if ($line | str length) >= 7 { return ($line | str substring 0..<7) }
    null
}

# Dirty-state signs for the prompt, matching starship.toml's [git_status]
# glyphs and order (deleted, renamed, modified, staged, untracked, ahead/behind).
# This spawns git once per prompt inside a repository; outside one the caller
# skips it. --no-optional-locks avoids racing an index refresh with the user's
# own git commands.
def git-status-signs [] {
    let result = (do -i {
        ^git --no-optional-locks status --porcelain=v2 --branch --untracked-files=normal
    } | complete)
    if ($result.exit_code? | default 1) != 0 { return '' }
    mut ahead = 0
    mut behind = 0
    mut staged = 0
    mut modified = 0
    mut deleted = 0
    mut renamed = 0
    mut untracked = 0
    for line in ($result.stdout | lines) {
        if ($line | str starts-with '# branch.ab ') {
            let ab = ($line | parse --regex '^# branch\.ab \+(?<ahead>\d+) -(?<behind>\d+)')
            if ($ab | is-not-empty) {
                $ahead = ($ab.0.ahead | into int)
                $behind = ($ab.0.behind | into int)
            }
        } else if ($line | str starts-with '? ') {
            $untracked += 1
        } else if ($line | str starts-with '1 ') {
            let xy = ($line | str substring 2..<4)
            let x = ($xy | str substring 0..<1)
            let y = ($xy | str substring 1..<2)
            if $x == 'D' or $y == 'D' {
                $deleted += 1
            } else {
                if $x == 'R' or $y == 'R' {
                    $renamed += 1
                } else if $x == 'M' or $x == 'T' or $x == 'A' {
                    $staged += 1
                }
                if $y == 'M' or $y == 'T' {
                    $modified += 1
                }
            }
        } else if ($line | str starts-with '2 ') {
            let xy = ($line | str substring 2..<4)
            let y = ($xy | str substring 1..<2)
            $renamed += 1
            if $y == 'M' or $y == 'T' {
                $modified += 1
            }
        } else if ($line | str starts-with 'u ') {
            $modified += 1
        }
    }
    let parts = ([
        (if $deleted > 0 { $'󰩹 ($deleted)' })
        (if $renamed > 0 { $'󰑕 ($renamed)' })
        (if $modified > 0 { $'󰝶 ($modified)' })
        (if $staged > 0 { $'󰐗 ($staged)' })
        (if $untracked > 0 { $'󰋗 ($untracked)' })
        (if $ahead > 0 { $'󰁠 ($ahead)' })
        (if $behind > 0 { $'󰁡 ($behind)' })
    ] | where {|part| $part != null })
    $parts | str join ' '
}

if ($env.DOTFILES_NU_STARSHIP? | default '0') == '1' and $starship_source != null {
    source $starship_source
    # starship's nu init clears PROMPT_INDICATOR but not the vi variants. With
    # edit_mode = vi, Nushell renders PROMPT_INDICATOR_VI_INSERT/NORMAL/VISUAL
    # and falls back to its own `: ` / `> `, so the prompt showed starship's
    # character followed by a second indicator (`❯ :`). Leave only starship's.
    $env.PROMPT_INDICATOR = {|| '' }
    $env.PROMPT_INDICATOR_VI_INSERT = {|| '' }
    $env.PROMPT_INDICATOR_VI_NORMAL = {|| '' }
    $env.PROMPT_INDICATOR_VI_VISUAL = {|| '' }
} else {
    $env.PROMPT_COMMAND = {||
        let dir = (match (do -i { $env.PWD | path relative-to $nu.home-dir }) {
            null => $env.PWD
            '' => '~'
            $rel => ('~' | path join $rel)
        })
        # Same glyphs as starship.toml's [os.symbols]: a single Tux for every
        # non-Windows platform drew a penguin on macOS.
        let os = (if $nu.os-info.name == 'windows' {
            '󰍲 ' # U+F0372 windows
        } else if $nu.os-info.name == 'macos' {
            ' ' # U+F179 apple
        } else if ('/etc/NIXOS' | path exists) {
            ' ' # U+F313 nixos
        } else {
            ' ' # U+F31A tux
        })
        let user = ($env.USER? | default ($env.USERNAME? | default 'user'))
        # `sys host` returns the full name (mac-juan.bonobo-fort.ts.net here); cut
        # at the first dot for the short name starship's hostname module showed.
        let machine = (((do -i { sys host | get hostname }) | default ($env.HOSTNAME? | default ($env.COMPUTERNAME? | default 'localhost'))) | split row '.' | first)
        let branch = (do -i { git-branch })
        let branch_part = (if $branch == null {
            ''
        } else {
            let signs = (do -i { git-status-signs })
            let signs_part = (if ($signs | is-empty) {
                ''
            } else {
                $' (ansi {fg: "#bb9af7"})($signs)(ansi reset)'
            })
            $' (ansi {fg: "#7aa2f7"}) ($branch)(ansi reset)($signs_part)'
        })
        $'(ansi {fg: "#7aa2f7"})($os)(ansi reset) (ansi {fg: "#7aa2f7"})($user)(ansi {fg: "#f7768e"})@($machine)(ansi reset) (ansi {fg: "#9aa5ce"})($dir)(ansi reset)($branch_part)' + (char nl)
    }

    $env.PROMPT_COMMAND_RIGHT = {||
        $'(ansi {fg: "#565f89"})at (date now | format date "%H:%M")(ansi reset)'
    }
    # edit_mode is vi, so nushell renders PROMPT_INDICATOR_VI_INSERT/_VI_NORMAL and
    # never PROMPT_INDICATOR. Leaving them unset silently fell back to nushell's own
    # cyan `: ` (insert) and `> ` (normal), which is why the prompt ended in `main:`.
    $env.PROMPT_INDICATOR = {|| $'(ansi {fg: "#c0caf5"})❯(ansi reset) ' }
    $env.PROMPT_INDICATOR_VI_INSERT = {|| $'(ansi {fg: "#c0caf5"})❯(ansi reset) ' }
    $env.PROMPT_INDICATOR_VI_NORMAL = {|| $'(ansi {fg: "#c0caf5"})❯(ansi reset) ' }
    $env.PROMPT_INDICATOR_VI_VISUAL = {|| $'(ansi {fg: "#c0caf5"})❯(ansi reset) ' }
    $env.PROMPT_MULTILINE_INDICATOR = {|| '  ' }
}

# A missing or stale atuin integration fails silently: history stops being
# recorded and `atuin output search` returns nothing, with no error anywhere.
# framearch lost output capture for weeks that way, through an init generated
# before pty-proxy existed. Only warn in an interactive shell, so `nu -c` output
# stays clean for scripts and hooks.
if $nu.is-interactive {
    let atuin_missing = ($atuin_source == null)
    let atuin_stale = (if $atuin_source == null { false } else {
        try { not (open $atuin_init --raw | str contains 'pty-proxy') } catch { true }
    })
    if $atuin_missing {
        print -e 'atuin: shell integration missing - run `just nushell-setup`; history and output capture stay off until then'
    } else if $atuin_stale {
        print -e 'atuin: shell integration is stale - run `just nushell-setup`; output capture needs a regenerated init'
    }
}

# Orphan reaper: an interactive REPL whose terminal died (closed Ghostty
# window, dead multiplexer pane) is reparented to launchd with stdio revoked,
# and reedline then spins `loop_iteration` forever. A live interactive shell
# always has a tty on fd 0, so bail out of the first prompt render when it
# doesn't. This only runs on prompt render
# (never for `nu -c` / scripts / piped stdin), and nushell already refuses to
# start a REPL on non-tty stdin, so legitimate uses are unaffected.
if $nu.os-info.name != "windows" {
    # `test` is a POSIX builtin; Windows has no equivalent, and the guard
    # would otherwise bail out of every native Windows REPL on first prompt.
    $env.config.hooks.pre_prompt = (
      [{ || if (^test -t 0 | complete | get exit_code) != 0 { exit } }]
      ++ ($env.config.hooks.pre_prompt | default [])
    )
}

# Keep the Nix daemon tools available in interactive Nu, but on macOS let
# env.nu order nix-darwin's /run/current-system/sw/bin ahead of the legacy
# scripted-installer profile instead of re-prepending that old profile here.
if ("/nix/var/nix/profiles/default/bin" | path exists) and not ($nu.os-info.name == "macos" and ("/run/current-system/sw/bin" | path exists)) {
    $env.PATH = ($env.PATH | prepend "/nix/var/nix/profiles/default/bin" | uniq)
}
# Restore owned Unix entrypoints before Pi's generated fallback.
# Native Windows keeps its generated .cmd launcher rather than a POSIX wrapper.
if $nu.os-info.name == "windows" {
    $env.PATH = ($env.PATH | prepend ($env.PI_CODING_AGENT_DIR | path join "bin") | uniq)
} else {
    $env.PATH = ($env.PATH | prepend [
        ($env.HOME | path join ".local/bin")
        ($env.PI_CODING_AGENT_DIR | path join "bin")
    ] | uniq)
}

# Fish semantics: when atuin is enabled it owns Ctrl-R for history search (its
# init does `bind ctrl-r _atuin_search`, replacing the default). Nushell's
# built-in history_menu also binds Ctrl-R, so null out its event to let atuin
# take over. Reedline ignores bindings whose event is null (documented in
# line_editor.html#removing-a-default-keybinding). Without atuin, keep Nu's own
# history menu.
if ($env.DOTFILES_NU_ATUIN? | default '1') != '0' and $atuin_source != null {
    $env.config.keybindings = (
        $env.config.keybindings
        | each {|kb|
            if ($kb.name? | default "") == "history_menu" {
                $kb | upsert event null
            } else {
                $kb
            }
        }
    )
}

# Modern replacements for externals that don't shadow Nushell builtins.
# Nu's own ls/open/find/ps/du/watch are structured and pipeline-friendly, so
# they stay intact.
alias ll = eza -la --icons=always
alias la = eza -a --icons=always
alias lt = eza --tree --icons=always
alias cat = bat --style=numbers,changes --theme=tokyonight_night
alias grep = rg
alias df = duf
alias top = btop

# Editors and common project tools.
alias v = nvim
alias vi = nvim
alias vim = nvim
alias g = git
alias gs = git status
alias gd = git diff
alias gds = git diff --staged
alias gc = git commit
alias gp = git push
alias gl = git log --oneline --graph --decorate
alias glg = git log --oneline --graph --decorate
alias j = just --justfile ($env.HOME | path join ".config/just/justfile")
alias b = bun
alias bi = bun install
alias br = bun run
alias bx = bunx
alias ssh-mosh = mosh
alias ssh-tunnel = autossh -M 0 -N
alias pi-sudo = sudo -iu pi-agent PI_CODING_AGENT_DIR=($env.PI_CODING_AGENT_DIR) -- pi

# Cross-platform file opener (macOS `open`, Linux `xdg-open`), without
# shadowing Nu's structured `open` builtin.
def --env open-file [path: string] {
    if $nu.os-info.name == "macos" {
        ^open $path
    } else if $nu.os-info.name == "windows" {
        ^explorer.exe $path
    } else {
        ^xdg-open $path
    }
}
alias openf = open-file

# WSL interop.
if ("/proc/version" | path exists) and (^cat /proc/version | str contains "Microsoft") {
    alias explorer = explorer.exe
}
