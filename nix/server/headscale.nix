{
  config,
  pkgs,
  lib,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
  ports = config.kp2pml30.server.ports;

  # Tagged nodes stop counting as their user's, so `kp2pml30@` means untagged personal devices
  policy = {
    groups."group:friends" = [ "nh5@" ];
    tagOwners = lib.genAttrs [
      "tag:admin"
      "tag:server"
      "tag:initrd"
      "tag:public-server"
      # ya-coder executor VMs
      "tag:ai"
      # canaries: peers see tags, so its name is private data
      data.network.canaries.tag
    ] (_: [ "${cfg.username}@" ]);
    hosts = lib.mapAttrs (_: ip: "${ip}/128") data.network.tailnet;
    acls = map (rule: { action = "accept"; } // rule) [
      {
        src = [ "tag:admin" ];
        dst = [ "*:*" ];
      }
      {
        src = [ "${cfg.username}@" ];
        dst = [
          "vdsina:*"
          # ssh, tailnet-services and webmail, mail clients, syncthing
          "nanopi-m5:22,443,465,993,4190,${toString syncthingPort}"
          "tag:public-server:*"
          "tag:admin:${toString syncthingPort}"
        ];
      }
      {
        src = [ "tag:server" ];
        dst = [
          "tag:server:*"
          "${data.network.canaries.tag}:22"
          "tag:admin:${toString syncthingPort}"
          # nanopi-m5's ya-coder harness drives the coder-mini executor
          "tag:admin:${toString coderMiniSshPort}"
        ];
      }
      {
        # the ya-coder harness uses mini's local models and resizes coder-mini, and Prometheus federates mini's metrics
        src = [ "nanopi-m5" ];
        dst = [ "tag:admin:${toString miniHttpPort}" ];
      }
      {
        src = [ "tag:ai" ];
        dst = [
          "tag:ai:*"
          # their MagicDNS forwards here first
          "vdsina:53"
        ];
      }
      {
        src = [ "group:friends" ];
        dst = [
          "tag:public-server:*"
          # their MagicDNS forwards here first
          "vdsina:53"
        ];
      }
    ];
  };
  syncthingPort = 22000;
  # coder-mini's kp2pml30.coder-vm.sshPort; vdsina doesn't evaluate the VM to read it
  coderMiniSshPort = 2222;
  # mini's nginx, ports.http in nix/personal/agent/local.nix
  miniHttpPort = 80;
in
lib.mkIf cfg.headscale {
  services.headscale = {
    enable = true;
    address = "127.0.0.1";
    port = ports.headscale;
    settings = {
      server_url = "https://wg.${cfg.hostname}";
      metrics_listen_addr = "127.0.0.1:${toString ports.headscale-metrics}";
      grpc_listen_addr = "127.0.0.1:${toString ports.headscale-grpc}";

      prefixes = {
        v4 = "10.10.0.0/24";
        v6 = "fd7a:115c:a1e0::/48";
        allocation = "sequential";
      };

      dns = {
        magic_dns = true;
        # Must be disjoint from server_url's hostname (wg.${cfg.hostname});
        # headscale refuses to start otherwise. Resolved only via MagicDNS.
        base_domain = data.network.tailnet-domain;
        # vdsina's CoreDNS first; MagicDNS falls back to the rest
        nameservers.global = [
          data.network.tailnet.vdsina
          "1.1.1.1"
          "9.9.9.9"
        ];
        # Mail clients reach nanopi-m5 directly; publicly mail. only takes delivery
        extra_records =
          lib.optional cfg.mail-relay {
            name = (import ./mail/common.nix data).fqdn;
            type = "AAAA";
            value = data.network.tailnet.nanopi-m5;
          }
          ++ lib.mapAttrsToList (_: s: {
            name = s.fqdn;
            type = "AAAA";
            value = s.ipv6;
          }) data.network.tailnet-services;
      };

      derp = {
        server = {
          enabled = true;
          region_id = 999;
          region_code = "kp2";
          region_name = "kp2 self-hosted";
          stun_listen_addr = "0.0.0.0:${toString ports.headscale-stun}";
        };
        # Also include the official DERP map as fallback.
        urls = [ "https://controlplane.tailscale.com/derpmap/default" ];
        auto_update_enabled = true;
        update_frequency = "24h";
      };

      logtail.enabled = false;

      policy = {
        mode = "file";
        path = pkgs.writeText "headscale-policy.json" (builtins.toJSON policy);
      };
    };
  };

  # Idempotently ensure the primary user exists. Pre-auth keys are minted
  # manually via `headscale preauthkeys create --reusable --tags tag:<role>` and
  # stored encrypted at dotfiles-private secrets/data/headscale-preauth/<id>.
  systemd.services.headscale-bootstrap = {
    description = "Ensure headscale users exist";
    wantedBy = [ "multi-user.target" ];
    after = [ "headscale.service" ];
    requires = [ "headscale.service" ];
    serviceConfig = {
      Type = "oneshot";
      User = "root";
    };
    script = ''
      ${config.services.headscale.package}/bin/headscale users list --output json \
        | ${pkgs.jq}/bin/jq -e '.[] | select(.name == "${cfg.username}")' >/dev/null \
        || ${config.services.headscale.package}/bin/headscale users create ${cfg.username}
    '';
  };
}
