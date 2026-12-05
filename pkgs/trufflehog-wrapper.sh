#!/bin/sh
# trufflehog with the Nix `--no-update` flag normalized.
#
# nixpkgs wraps trufflehog to always pass `--no-update`: the store is read-only,
# so trufflehog's self-updater must not run. Callers that pass the flag
# themselves reach Kong's global-flag parser with it twice and abort before
# scanning anything. funes always passes it (src/scan.rs), which is why every
# `funes push` and `funes scrub` failed with
#     trufflehog: error: flag 'no-update' cannot be repeated
#
# So: keep the caller's first `--no-update` and drop later copies, or add one
# when the caller passed none (nixpkgs' behaviour). Arguments after a bare `--`
# are left untouched.
set -eu

real='@wrapped@'
seen=''
literal=''

i=0
n=$#
while [ "$i" -lt "$n" ]; do
    arg=$1
    shift
    i=$((i + 1))

    if [ -n "$literal" ]; then
        set -- "$@" "$arg"
        continue
    fi

    case $arg in
        --)
            literal=1
            set -- "$@" "$arg"
            ;;
        --no-update | --no-update=*)
            if [ -z "$seen" ]; then
                seen=1
                set -- "$@" "$arg"
            fi
            ;;
        *)
            set -- "$@" "$arg"
            ;;
    esac
done

# Prepending keeps nixpkgs' argument order (`--no-update` before the
# subcommand) instead of appending a global flag after positional arguments.
if [ -z "$seen" ]; then
    exec "$real" --no-update "$@"
fi
exec "$real" "$@"
