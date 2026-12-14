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
  host = config.kp2pml30.short-hostname;
  services = data.network.tailnet-services;
  ours = lib.filterAttrs (_: s: s.machine == host) services;
  fqdns = lib.mapAttrsToList (_: s: s.fqdn) ours;
  cert = "tailnet-services";
  listen443 = [
    {
      addr = "[${data.network.tailnet.${host}}]";
      port = 443;
      ssl = true;
    }
  ];
in
{
  options.kp2pml30.server.tailnet-services = lib.mkOption {
    type = lib.types.attrsOf lib.types.port;
    default = { };
    description = "Localhost ports this host's nginx serves to the tailnet, by dotfiles-private data/network.toml tailnet-services name";
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.tailnet-services != { }) {
      assertions = [
        {
          assertion = lib.attrNames cfg.tailnet-services == lib.attrNames ours;
          message = "kp2pml30.server.tailnet-services serves [${toString (lib.attrNames cfg.tailnet-services)}], dotfiles-private data/network.toml places [${toString (lib.attrNames ours)}] on ${host}";
        }
        {
          assertion = cfg.tunnel == "host";
          message = "tailnet-services' HTTP-01 challenge arrives over the tunnel";
        }
      ];

      security.acme.certs.${cert} = {
        domain = lib.head fqdns;
        extraDomainNames = lib.tail fqdns;
        listenHTTP = ":${toString ports.tailnet-acme}";
      };
      systemd.services."acme-order-renew-${cert}" = {
        wants = [ "tunnel-keys.service" ];
        after = [ "tunnel-keys.service" ];
      };
      networking.firewall.interfaces.${tun.interface}.allowedTCPPorts = [ ports.tailnet-acme ];
      users.users.nginx.extraGroups = [ config.security.acme.certs.${cert}.group ];

      services.nginx = {
        enable = true;
        recommendedProxySettings = true;
        recommendedTlsSettings = true;
        virtualHosts = {
          # Unknown names get no certificate
          "_tailnet" = {
            default = true;
            rejectSSL = true;
            listen = listen443;
          };
        }
        // lib.mapAttrs' (
          name: port:
          lib.nameValuePair ours.${name}.fqdn {
            useACMEHost = cert;
            onlySSL = true;
            listen = listen443;
            locations."/" = {
              proxyPass = "http://127.0.0.1:${toString port}";
              proxyWebsockets = true;
            };
          }
        ) cfg.tailnet-services;
      };
    })

    (lib.mkIf (cfg.tunnel == "relay" && cfg.nginx) {
      services.nginx.virtualHosts = lib.mapAttrs' (
        _: s:
        lib.nameValuePair s.fqdn {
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
          locations."/.well-known/acme-challenge/".proxyPass =
            "http://${tun.${s.machine}.ipv4}:${toString ports.tailnet-acme}";
          locations."/".return = "404";
        }
      ) services;
    })
  ];
}
