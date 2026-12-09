# sshd starts a commandless login with argv exactly ["-nu"]. Check it so a
# requested command or an explicitly launched Nu is never replaced.
if $nu.is-interactive and ($env.SSH_TTY? | is-not-empty) and (is-terminal --stdin) and (is-terminal --stdout) {
    let argv = (try { open --raw $"/proc/($nu.pid)/cmdline" | into string } catch { "" })
    let pinned = ($nu.home-dir | path join ".nix-profile" "bin" "nu")
    if $argv == $"-nu(char nul)" and ($nu.current-exe | path expand) != ($pinned | path expand) {
        if (^/usr/bin/test -x $pinned | complete).exit_code == 0 {
            exec $pinned --login
        }
    }
}
