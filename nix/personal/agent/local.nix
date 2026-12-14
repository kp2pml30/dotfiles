{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30;
  ollama = config.services.ollama;
  # mcpjungle = pkgs.callPackage ./mcpjungle.nix { };

  inkling = "hf.co/ISTA-DASLab/Inkling-2-Mini-GSQ-RCO-GGUF:IQ3_S";
  # The GGUF's stops include the headers the model opens every reply with, so chat replies came back empty
  inklingModelfile = pkgs.writeText "inkling2.Modelfile" ''
    FROM ${inkling}
    PARAMETER stop "<|content_model_end_sampling|>"
    PARAMETER stop "<|message_user|>"
    PARAMETER num_ctx 131072
  '';
in
{
  config = lib.mkIf (cfg.agent.enable && cfg.agent.local) {
    services.ollama = {
      enable = true;
      package = pkgs.ollama-vulkan;
      # Only tailscale0 is trusted, so the tailnet ACL decides who else gets in
      host = "[::]";
      # pulled on service start, so embeddings keep working offline
      loadModels = [ "hf.co/Qwen/Qwen3-Embedding-0.6B-GGUF:Q8_0" ];
      environmentVariables = {
        # only 8 of inkling2's layers attend globally, so 128k of KV is ~2.2 GB next to its 11 GB of weights
        OLLAMA_FLASH_ATTENTION = "1";
        OLLAMA_KV_CACHE_TYPE = "q8_0";
      };
    };

    systemd.services.ollama-inkling2 = {
      description = "Derive inkling2 from the Inkling-2 GGUF";
      wantedBy = [ "ollama.service" ];
      wants = [ "network-online.target" ];
      after = [
        "ollama.service"
        "network-online.target"
      ];
      bindsTo = [ "ollama.service" ];
      inherit (config.systemd.services.ollama) environment;
      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        Restart = "on-failure";
        RestartSec = "10s";
      };
      script = ''
        ${lib.getExe ollama.package} pull ${inkling}
        ${lib.getExe ollama.package} create inkling2 -f ${inklingModelfile}
      '';
    };

    # environment.systemPackages = [ mcpjungle ];

    # per-user, so registered stdio servers inherit the session's environment
    #    home-manager.users.${cfg.username}.systemd.user.services.mcpjungle = {
    #      Unit.Description = "MCP gateway and registry";
    #      Install.WantedBy = [ "default.target" ];
    #      Service = {
    #        ExecStart = "${lib.getExe mcpjungle} start --host 127.0.0.1 --sqlite-db-path %S/mcpjungle/mcpjungle.db";
    #        StateDirectory = "mcpjungle";
    #        Restart = "on-failure";
    #      };
    #    };
  };
}
