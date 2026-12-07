# Memoryfield's embedding endpoint, shared by the Arch (Home Manager) and
# NixOS (system service) sides so the two cannot drift.
#
# Runs nixpkgs' own llama.cpp, on the CPU on purpose: nomic-embed-text is a
# 137M-parameter model, the GPU belongs to the host's Halo Box router build,
# and this keeps memory search independent of whatever llama.cpp fork the host
# happens to run.
#
# Binds to the tailnet address only. It retries address discovery (the tailnet
# may come up after the unit) and exits non-zero instead of falling back to a
# public interface, so a failed boot never exposes an unauthenticated endpoint.
{ llama-cpp, tailscale, writeShellScript }:

writeShellScript "memoryfield-llama-embedding" ''
  set -eu
  attempts=0
  while [ "$attempts" -lt 30 ]; do
    ip="$(${tailscale}/bin/tailscale ip -4 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      exec ${llama-cpp}/bin/llama-server \
        --hf-repo nomic-ai/nomic-embed-text-v1.5-GGUF:Q8_0 \
        --embedding --pooling mean \
        --host "$ip" --port 8001 \
        --threads 8 --batch-size 512
    fi
    attempts=$((attempts + 1))
    sleep 2
  done
  echo "Tailscale IPv4 address did not become available" >&2
  exit 1
''
