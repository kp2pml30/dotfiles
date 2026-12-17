{
  config,
  pkgs,
  lib,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
in
{
  options.kp2pml30.server = {
    username = lib.mkOption {
      type = lib.types.str;
      default = "kp2pml30";
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      default = null;
    };

    nginx = lib.mkEnableOption "";

    forgejo = lib.mkEnableOption "";
    forgejo-relay = lib.mkEnableOption "public forgejo front relaying HTTP and ssh to nanopi-m5";
    hooks = lib.mkEnableOption "webhooks and mail classifier";
    hooks-relay = lib.mkEnableOption "public hooks front relaying to nanopi-m5";
    zulip = lib.mkEnableOption "Zulip chat in containers";
    zulip-relay = lib.mkEnableOption "public zulip front relaying to nanopi-m5";

    tunnel = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.enum [
          "relay"
          "host"
        ]
      );
      default = null;
      description = "Side of the vdsina (relay) <-> nanopi-m5 (host) WireGuard tunnel";
    };

    nora = lib.mkEnableOption "nora package cache for the tailnet";
    embeddings = lib.mkEnableOption "llama.cpp embeddings model for the ya-coder harness";
    grafana = lib.mkEnableOption "grafana over a local prometheus, for the tailnet";
    prometheus = lib.mkEnableOption "prometheus over this host's local exporters";
    minecraft = lib.mkEnableOption "Paper server in a container, its own tag:public-server tailnet node";

    dns = lib.mkEnableOption "";
    nix-cache = lib.mkEnableOption "";
    xray = lib.mkEnableOption "";
    headscale = lib.mkEnableOption "";
    mail-relay = lib.mkEnableOption "public mail front forwarding to nanopi-m5";
    mail-trusted = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      description = "Outside sender addresses, per account, its tag-suspect sieve trusts on a DMARC pass";
    };

    zoneExtraRecords = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Raw records appended to the hostname's zone";
    };

    sitePath = lib.mkOption {
      type = lib.types.str;
    };
  };

  imports = [
    ./ports.nix
    ./ssh.nix
    ./nginx.nix
    ./boot.nix
    ./site.nix
    ./tunnel.nix
    ./ingress.nix
    ./forgejo.nix
    ./nora.nix
    ./embeddings.nix
    ./grafana.nix
    ./prometheus.nix
    ./hooks.nix
    ./dns.nix
    ./nix-cache.nix
    ./xray.nix
    ./headscale.nix
    ./minecraft.nix
    ./zulip.nix
    ./tailnet-services.nix
    ./canaries.nix
    ./mail/relay.nix
    ./secrets.nix
    ./firewall.nix
  ];

  config = lib.mkMerge [
    # Guarded so nix/server imports on hosts with no services (the nginx user
    # is undefined otherwise).
    (lib.mkIf cfg.nginx {
      users.groups.certreaders = {
        gid = data.gids.certreaders;
      };
      users.users.nginx.extraGroups = [ "certreaders" ];
    })
    {
      kp2pml30.machine-kind = "server";

      security.pam.sshAgentAuth.enable = true;

      users.users."${cfg.username}" = {
        isNormalUser = true;
        uid = data.uids."${cfg.username}";
        openssh.authorizedKeys.keys = [
          data.ssh-keys.kp2pml30-personal-pc
        ];
        # Only join groups that exist on this host (acme needs nginx).
        extraGroups = [
          "wheel"
        ]
        ++ lib.optional config.networking.networkmanager.enable "networkmanager"
        ++ lib.optional cfg.nginx "acme"
        ++ lib.optional config.virtualisation.docker.enable "docker"
        # ya-tui on mini forwards the harness socket over ssh as this user
        ++ lib.optional (config.kp2pml30 ? ya-coder) config.kp2pml30.ya-coder.socketGroup;
        hashedPassword = "$6$UK6oHr2gPRYD4Rak$lgF.mYReC0jahNuI4kt0j/CsrajVzMprvp3HgjKwwsjYHU6/Ur9jfROXZbKhhpyCLRmnlCpWeRCbHEYO/jhIv/";
      };
    }
  ];
}
