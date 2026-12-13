{
  config,
  lib,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
  name = "minecraft";
  iface = "ve-${name}";
  dataDir = "/var/lib/minecraft";
  inherit (config.time) timeZone;

  # Internet only: not the host, the LAN, Docker's bridges or the tailnet via the host
  privateRanges = [
    "10.0.0.0/8"
    "100.64.0.0/10"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
  ];
  # mangle runs before Docker's filter chains, which would accept its bridges
  isolation =
    map (net: {
      cmd = "iptables";
      rule = "FORWARD -i ${iface} -d ${net} -j DROP";
    }) privateRanges
    ++ [
      {
        cmd = "ip6tables";
        rule = "FORWARD -i ${iface} -j DROP";
      }
      {
        cmd = "ip46tables";
        rule = "INPUT -i ${iface} -m conntrack ! --ctstate ESTABLISHED,RELATED -j DROP";
      }
    ];
in
lib.mkIf cfg.minecraft {
  # Its own tailnet node, enrolled once by hand with a `--tags tag:public-server` key in a file:
  # nixos-container run minecraft -- tailscale login --login-server=https://wg.kp2pml30.moe --auth-key=file:<path>
  containers.${name} = {
    autoStart = true;
    privateNetwork = true;
    hostAddress = "10.233.0.1";
    localAddress = "10.233.0.2";
    enableTun = true;
    bindMounts.${dataDir} = {
      hostPath = dataDir;
      isReadOnly = false;
    };

    config =
      { config, pkgs, ... }:
      {
        system.stateVersion = "26.11";
        time.timeZone = timeZone;

        networking.useHostResolvConf = false;
        networking.nameservers = [
          "1.1.1.1"
          "9.9.9.9"
        ];

        services.tailscale = {
          enable = true;
          openFirewall = true;
          # vdsina's resolver is out of reach; routes carry the custom 10.10.0.0/24 prefix
          extraSetFlags = [
            "--accept-dns=false"
            "--accept-routes"
          ];
        };
        networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
          25565
        ];

        services.minecraft-server = {
          enable = true;
          eula = true;
          package = pkgs.papermc;
          inherit dataDir;
          jvmOpts = "-Xms1G -Xmx4G";
        };
        # Paper fchowns its own files; other filtered syscalls (spark's perf_event_open) fail instead of SIGSYS
        systemd.services.minecraft-server.serviceConfig = {
          SystemCallFilter = lib.mkAfter [ "@chown" ];
          SystemCallErrorNumber = "EPERM";
        };
        users.users.minecraft.uid = data.uids.minecraft;
        users.groups.minecraft.gid = data.gids.minecraft;
      };
  };

  systemd.tmpfiles.rules = [
    "d ${dataDir} 0700 ${toString data.uids.minecraft} ${toString data.gids.minecraft} -"
  ];

  networking.nat = {
    enable = true;
    internalInterfaces = [ iface ];
  };
  networking.firewall.extraCommands = lib.concatMapStrings (r: ''
    ${r.cmd} -t mangle -I ${r.rule}
  '') isolation;
  networking.firewall.extraStopCommands = lib.concatMapStrings (r: ''
    ${r.cmd} -t mangle -D ${r.rule} 2>/dev/null || true
  '') isolation;
}
