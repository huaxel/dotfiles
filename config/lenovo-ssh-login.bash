# Sourced by login Bash instead of ~/.profile; keep Debian's normal setup.
# shellcheck shell=bash
if [[ -r "$HOME/.profile" ]]; then
    # shellcheck source=/dev/null
    source "$HOME/.profile"
fi

# SSH commands (even with a PTY), transfers and local logins stay in Bash.
if [[ $- == *i* && -n ${SSH_TTY:-} && -z ${BASH_EXECUTION_STRING+x} &&
      -t 0 && -t 1 && -x "$HOME/.nix-profile/bin/nu" ]]; then
    exec "$HOME/.nix-profile/bin/nu" --login
fi
