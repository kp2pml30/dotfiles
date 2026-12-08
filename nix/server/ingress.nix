{
  config,
  lib,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
  ports = cfg.ports;
  tun = data.network.tunnel;
  upstream = "nanopi-ingress";
in
{
  options.kp2pml30.server.ingress.forward = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    description = "Domains whose HTTP traffic vdsina relays to nanopi-m5's nginx";
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.ingress.forward != [ ]) {
      assertions = [
        {
          assertion = cfg.tunnel == "relay" && cfg.nginx;
          message = "ingress.forward needs the tunnel relay and nginx";
        }
      ];

      # Reused connections save a ~270 ms tunnel round trip per request
      services.nginx.upstreams.${upstream} = {
        servers."${tun.nanopi-m5.ipv4}:${toString ports.ingress-http}" = { };
        extraConfig = "keepalive 16;";
      };
      # The stock $connection_upgrade sends "close", which defeats keepalive
      services.nginx.commonHttpConfig = ''
        map $http_upgrade $kp2_ingress_connection {
          default upgrade;
          "" "";
        }
      '';

      services.nginx.virtualHosts = lib.genAttrs cfg.ingress.forward (_: {
        enableACME = true;
        acmeRoot = "/var/lib/acme/acme-challenge";
        listen = [
          {
            addr = "0.0.0.0";
            port = 80;
          }
          {
            addr = "[::]";
            port = 80;
          }
        ];
        locations."/" = {
          proxyPass = "http://${upstream}";
          # nanopi-m5's vhost enforces its own limit
          extraConfig = ''
            proxy_http_version 1.1;
            proxy_set_header Upgrade $http_upgrade;
            proxy_set_header Connection $kp2_ingress_connection;
            client_max_body_size 0;
            proxy_request_buffering off;
          '';
        };
      });
    })

    # Each service adds its own virtualHost, served on the tunnel address only
    (lib.mkIf (cfg.tunnel == "host") {
      services.nginx = {
        enable = true;
        recommendedProxySettings = true;
        defaultListen = [
          {
            addr = tun.nanopi-m5.ipv4;
            port = ports.ingress-http;
          }
        ];
        virtualHosts."_" = {
          default = true;
          locations."/".return = "444";
        };
      };

      # nginx may start before the tunnel brings its address up
      boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;
      networking.firewall.interfaces.${tun.interface}.allowedTCPPorts = [ ports.ingress-http ];
    })
  ];
}
