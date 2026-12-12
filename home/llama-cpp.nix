# User files for hosts that run local inference.
{ config, lib, pkgs, ... }:

{
  home.activation.renderLlamaModels = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    AWK=${pkgs.gawk}/bin/awk ${pkgs.bash}/bin/bash ${../scripts/render-llama-models.sh} \
      ${if pkgs.stdenv.hostPlatform.isDarwin then "macos" else "linux"} \
      ${if pkgs.stdenv.hostPlatform.isDarwin then "${config.home.homeDirectory}/.cache/huggingface/hub" else "/mnt/ai_models/models"} \
      "${config.home.homeDirectory}/.config/llama.cpp/models.ini" \
      ${../llama-models.ini}
  '';

  home.file.".config/llama.cpp/.python-version".source = ../config/llama.cpp/.python-version;
  home.file.".config/llama.cpp/MODELS.md".source = ../config/llama.cpp/MODELS.md;
  home.file.".config/llama.cpp/download-models.py".source = ../config/llama.cpp/download-models.py;
  home.file.".config/llama.cpp/main.py".source = ../config/llama.cpp/main.py;
  home.file.".config/llama.cpp/mcp-servers.json".source = ../config/llama.cpp/mcp-servers.json;
  home.file.".config/llama.cpp/pyproject.toml".source = ../config/llama.cpp/pyproject.toml;
  home.file.".config/llama.cpp/sync-mcp-configs.py".source = ../config/llama.cpp/sync-mcp-configs.py;
  home.file.".config/llama.cpp/uv.lock".source = ../config/llama.cpp/uv.lock;

  sops.secrets."llama-webui-config" = {
    format = "binary";
    sopsFile = ../secrets/llama-webui-config.json.enc;
    path = "${config.home.homeDirectory}/.config/llama.cpp/webui-config.json";
    mode = "0600";
  };
}
