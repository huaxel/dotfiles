# trufflehog as nixpkgs builds it, with a wrapper that tolerates a caller
# passing `--no-update` itself.
#
# nixpkgs' wrapper injects `--no-update` (the store is read-only, so the
# self-updater must not run). funes also passes it on every scan, and Kong
# rejects the flag twice:
#   trufflehog: error: flag 'no-update' cannot be repeated
# so every `funes push` and `funes scrub` failed before scanning. Upstream
# nixpkgs (master, 2026-12) still injects it unconditionally, so the fix lives
# here. See ./trufflehog-wrapper.sh.
{ trufflehog }:
trufflehog.overrideAttrs (old: {
  # Replaces upstream's postInstall wholesale, so the first line below is
  # nixpkgs' own (keep it in sync: if upstream renames those helpers, this
  # build fails on the `rm`), and the wrapper replaces upstream's
  # `wrapProgram ... --add-flags --no-update`.
  postInstall = ''
    rm $out/bin/{generate,snifftest}

    mv $out/bin/trufflehog $out/bin/.trufflehog-wrapped
    install -D -m755 ${./trufflehog-wrapper.sh} $out/bin/trufflehog
    substituteInPlace $out/bin/trufflehog \
      --replace-fail '@wrapped@' "$out/bin/.trufflehog-wrapped"
  '';
})
