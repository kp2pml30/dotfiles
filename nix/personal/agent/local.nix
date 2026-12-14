{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30;
  # mcpjungle = pkgs.callPackage ./mcpjungle.nix { };

  llamaServer = lib.getExe' pkgs.llama-cpp-vulkan "llama-server";

  hf =
    repo: rev: file: hash:
    pkgs.fetchurl {
      url = "https://huggingface.co/${repo}/resolve/${rev}/${file}";
      inherit hash;
    };
  inklingRepo = hf "ISTA-DASLab/Inkling-2-Mini-GSQ-RCO-GGUF" "f0da1097633dd7c2f5733e4077cff861be122245";
  inkling = inklingRepo "Inkling-2-Mini-GSQ-RCO-IQ3_S.gguf" "sha256-ijUVN0w82bZaFnexfoBbseMt+OmHVuXw0v4YN9YqpMs=";
  inklingMmproj = inklingRepo "mmproj-Inkling-2-Mini-BF16.gguf" "sha256-T4YI0HmlgcWFtQK0VmMNk1Bm4jgsU6pLKu8KIxUFtLo=";
  embedding =
    hf "Qwen/Qwen3-Embedding-0.6B-GGUF" "370f27d7550e0def9b39c1f16d3fbaa13aa67728"
      "Qwen3-Embedding-0.6B-Q8_0.gguf"
      "sha256-BlB8e0JohGnE5ymLCh4W3v8GyvKRzwpbJ4wwgknD5Dk=";

  ports = {
    # the only port the tailnet reaches; dotfiles' headscale ACL and dotfiles-private's ya-coder local profile name it
    http = 80;
    inkling2 = 8081;
    embeddings = 8082;
    prometheus = 9090;
    node = 9100;
    gpu = 9835;
  };
  local = port: "127.0.0.1:${toString port}";

  llama = name: description: port: args: {
    inherit description;
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    environment = {
      # without the RTX, Vulkan would fall back to the 780M iGPU and system RAM; this makes it a start failure
      VK_DRIVER_FILES = "/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json";
      # the driver's shader cache, else every start and wake recompiles
      XDG_CACHE_HOME = "%C/llama-${name}";
    };
    serviceConfig = {
      ExecStart = lib.escapeShellArgs (
        [
          llamaServer
          "--host"
          "127.0.0.1"
          "--port"
          port
          "--metrics"
          "--no-webui"
          # VK_DRIVER_FILES leaves the RTX as the only device
          "--device"
          "Vulkan0"
          # explicit placement below fails loudly instead of silently spilling to CPU
          "--fit"
          "off"
          # frees VRAM like Ollama's keep_alive did; reloads from the page cache
          "--sleep-idle-seconds"
          300
        ]
        ++ args
      );
      Restart = "on-failure";
      RestartSec = "10s";
      CacheDirectory = "llama-${name}";

      DynamicUser = true;
      # GPU access
      PrivateDevices = false;
      CapabilityBoundingSet = [ "" ];
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      RestrictNamespaces = true;
      SystemCallArchitectures = "native";
    };
  };
in
{
  config = lib.mkIf (cfg.agent.enable && cfg.agent.local) {
    systemd.services.llama-inkling2 =
      llama "inkling2" "llama.cpp serving inkling2 (Inkling-2 Mini)" ports.inkling2
        [
          "--model"
          inkling
          "--mmproj"
          inklingMmproj
          "--alias"
          "inkling2"
          "--jinja"
          # only 8 of its layers attend globally, so 128k of q8 KV is ~2.2 GB next to 11 GB of weights on 16 GB
          # dotfiles-private's context_windows.inkling2 mirrors it
          "--ctx-size"
          131072
          "--parallel"
          1
          "--n-gpu-layers"
          "all"
          "--flash-attn"
          "on"
          "--cache-type-k"
          "q8_0"
          "--cache-type-v"
          "q8_0"
        ];

    systemd.services.llama-embeddings =
      llama "embeddings" "llama.cpp serving Qwen3 embeddings" ports.embeddings
        [
          "--model"
          embedding
          # the name the harness has always asked for, from when Ollama served it
          "--alias"
          "hf.co/Qwen/Qwen3-Embedding-0.6B-GGUF:Q8_0"
          "--embedding"
          # Ollama's size; an input must fit in 1 ubatch, whose compute buffer grows with it (8192 took 2 GB)
          "--ctx-size"
          4096
          "--ubatch-size"
          4096
          "--batch-size"
          4096
          "--parallel"
          1
          "--n-gpu-layers"
          "all"
        ];

    # Only tailscale0 is trusted, so the tailnet ACL decides who else gets in
    services.nginx = {
      enable = true;
      recommendedProxySettings = true;
      virtualHosts.tailnet = {
        default = true;
        listen = [
          {
            addr = "[::]";
            port = ports.http;
          }
        ];
        extraConfig = ''
          # 128k-token prompts and images
          client_max_body_size 64m;
        '';
        locations = {
          "/".return = "404";
          "/v1/" = {
            proxyPass = "http://${local ports.inkling2}";
            extraConfig = ''
              proxy_buffering off;
              # a 16k-token generation took 7 minutes
              proxy_read_timeout 1h;
            '';
          };
          "= /v1/embeddings".proxyPass = "http://${local ports.embeddings}";
          # all of mini's metrics, for nanopi-m5's Prometheus
          "= /federate".proxyPass = "http://${local ports.prometheus}";
        };
      };
    };

    services.prometheus = {
      enable = true;
      listenAddress = "127.0.0.1";
      port = ports.prometheus;
      globalConfig.scrape_interval = "15s";
      exporters = {
        node = {
          enable = true;
          listenAddress = "127.0.0.1";
          port = ports.node;
        };
        nvidia-gpu = {
          enable = true;
          listenAddress = "127.0.0.1";
          port = ports.gpu;
        };
      };
      scrapeConfigs =
        lib.mapAttrsToList
          (job_name: port: {
            inherit job_name;
            static_configs = [
              {
                targets = [ (local port) ];
                # federated next to nanopi-m5's own jobs, which also sit on 127.0.0.1
                labels.instance = "mini";
              }
            ];
          })
          {
            node = ports.node;
            gpu = ports.gpu;
            inkling2 = ports.inkling2;
            embeddings = ports.embeddings;
          };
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
