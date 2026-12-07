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
  fqdn = "${config.kp2pml30.short-hostname}.ts.kp2pml30.moe";
  dataDir = config.services.grafana.dataDir;
  secretKey = "${dataDir}/secret-key";
  adminPassword = "${dataDir}/admin-password";
in
{
  config = lib.mkIf cfg.grafana {
    kp2pml30.server.prometheus = true;

    services.grafana = {
      enable = true;
      settings = {
        # Not opened in the firewall: reachable over the trusted tailnet only
        server = {
          http_addr = "::";
          http_port = ports.grafana;
          domain = fqdn;
          root_url = "http://${fqdn}:${toString ports.grafana}/";
        };
        security = {
          secret_key = "$__file{${secretKey}}";
          # Read only when grafana creates its database
          admin_password = "$__file{${adminPassword}}";
        };
        analytics = {
          reporting_enabled = false;
          check_for_updates = false;
          check_for_plugin_updates = false;
        };
      };
      provision = {
        enable = true;
        datasources.settings.datasources = [
          {
            name = "Prometheus";
            uid = "prometheus";
            type = "prometheus";
            url = "http://127.0.0.1:${toString ports.prometheus}";
            isDefault = true;
          }
        ]
        ++ lib.optional (cfg.tunnel == "host") {
          name = "Prometheus vdsina";
          uid = "prometheus-vdsina";
          type = "prometheus";
          # vdsina's ports module has the same defaults
          url = "http://${tun.vdsina.ipv4}:${toString ports.prometheus}";
        };
      };
    };

    # Machine-local secrets: nothing else needs them, and they survive in the state directory
    systemd.services.grafana.preStart = ''
      umask 077
      for f in ${secretKey} ${adminPassword}; do
        [ -s "$f" ] || head -c 24 /dev/urandom | base64 >"$f"
      done
    '';
  };
}
