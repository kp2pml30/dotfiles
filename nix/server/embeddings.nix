{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30.server;

  model = pkgs.fetchurl {
    url = "https://huggingface.co/mradermacher/granite-embedding-small-english-r2-GGUF/resolve/2b2ad9b58f3e382821e007f4c924101d6bd4a5e2/granite-embedding-small-english-r2.Q8_0.gguf";
    hash = "sha256-1LQfXX23EoBnIhA6HGq6Lw/pn3d0BQHW8xPIJAZB8UU=";
  };
in
{
  config = lib.mkIf cfg.embeddings {
    systemd.services.llama-embeddings = {
      description = "llama.cpp serving Granite embeddings";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe' pkgs.llama-cpp "llama-server")
          "--host"
          "127.0.0.1"
          "--port"
          cfg.ports.embeddings
          "--metrics"
          "--no-webui"
          "--model"
          model
          # dotfiles-private's knowledge.embedder names it
          "--alias"
          "granite-embedding-small-english-r2"
          "--embedding"
          # an input must fit in 1 ubatch, and knowledge_search does not bound its query
          "--ctx-size"
          8192
          "--ubatch-size"
          8192
          "--batch-size"
          8192
          "--parallel"
          1
          "--threads"
          4
        ];
        # the A72 cores; adding the A53 ones gains at most 20%
        CPUAffinity = "4-7";
        Restart = "on-failure";
        RestartSec = "10s";

        DynamicUser = true;
        CapabilityBoundingSet = "";
        LockPersonality = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };
  };
}
