{
  config,
  lib,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
  inherit (cfg) ports;
  tun = data.network.tunnel;
  relay = cfg.tunnel == "relay";
  local = port: "127.0.0.1:${toString port}";
in
{
  config = lib.mkIf cfg.prometheus (
    lib.mkMerge [
      {
        services.prometheus = {
          enable = true;
          # Only nanopi-m5 is on the tunnel; tailscale0 is trusted, so binding everywhere would open it to the tailnet
          listenAddress = if relay then tun.vdsina.ipv4 else "127.0.0.1";
          port = ports.prometheus;
          exporters.node = {
            enable = true;
            listenAddress = "127.0.0.1";
            port = ports.prometheus-node;
          };
          scrapeConfigs =
            lib.mapAttrsToList
              (job_name: target: {
                inherit job_name;
                static_configs = [ { targets = [ target ]; } ];
              })
              (
                {
                  node = local ports.prometheus-node;
                }
                // lib.optionalAttrs cfg.forgejo { forgejo = local ports.forgejo; }
                // lib.optionalAttrs cfg.embeddings { embeddings = local ports.embeddings; }
                // lib.optionalAttrs cfg.headscale { headscale = local ports.headscale-metrics; }
                // lib.optionalAttrs config.services.coredns.enable { coredns = local ports.coredns-metrics; }
                // lib.optionalAttrs (config.kp2pml30 ? ya-coder) { ya-coder = local ports.ya-coder-metrics; }
                // lib.optionalAttrs config.kp2pml30.sync-files.enable {
                  syncthing = config.services.syncthing.settings.gui.address;
                }
              )
            # the headscale ACL lets only nanopi-m5 reach mini; mini's own Prometheus collects GPU and model metrics
            ++ lib.optional (config.kp2pml30.short-hostname == "nanopi-m5") {
              job_name = "mini";
              metrics_path = "/federate";
              params."match[]" = [ ''{job=~".+"}'' ];
              honor_labels = true;
              scrape_interval = "15s";
              static_configs = [ { targets = [ "[${data.network.tailnet.mini}]:80" ]; } ];
            };
        };
      }

      (lib.mkIf relay {
        # Fails to bind until the tunnel brings its address up, however late that is
        systemd.services.prometheus = {
          startLimitIntervalSec = 0;
          serviceConfig.RestartSec = "5s";
        };
        networking.firewall.interfaces.${tun.interface}.allowedTCPPorts = [ ports.prometheus ];
      })
    ]
  );
}
