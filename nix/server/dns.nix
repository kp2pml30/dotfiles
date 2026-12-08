{
  config,
  pkgs,
  lib,
  self,
  nixpkgs,
  kp2pml30-moe,
  system,
  data,
  ...
}@args:
let
  cfg = config.kp2pml30.server;
  ports = config.kp2pml30.server.ports;

  hostname = cfg.hostname;
  # Not on the DoT/DoH blocks: they forward to :53, which counts their queries already
  metrics = "prometheus 127.0.0.1:${toString ports.coredns-metrics}";

  relName =
    fullAddr:
    let
      stripped = lib.removeSuffix ".${hostname}" fullAddr;
    in
    if stripped == fullAddr then "@" else stripped;

  domainEntries =
    lib.mapAttrsToList (_: v: {
      name = relName v.fqdn;
      inherit (v) ipv4 ipv6;
    }) data.network.addresses
    # vdsina relays their HTTP-01 challenges; MagicDNS overrides them on the tailnet
    ++ lib.mapAttrsToList (_: v: {
      name = relName v.fqdn;
      inherit (data.network.machines.vdsina) ipv4 ipv6;
    }) data.network.tailnet-services;

  zoneRecords = lib.concatMapStringsSep "\n" (
    e:
    "${e.name} IN A ${e.ipv4}\n"
    + "${e.name} IN AAAA ${e.ipv6}\n"
    + "${e.name} IN HTTPS 1 . alpn=h2,http/1.1 ipv4hint=${e.ipv4} ipv6hint=${e.ipv6}"
  ) domainEntries;

  zoneFile = pkgs.writeText "${hostname}.zone" ''
    $ORIGIN ${hostname}.
    $TTL 300
    @ IN SOA dns.${hostname}. admin.${hostname}. ( 1 3600 600 604800 300 )
    @ IN NS dns.${hostname}.
    @ IN NS dns2.${hostname}.
    www IN CNAME ${hostname}.
    ${zoneRecords}
    ${cfg.zoneExtraRecords}
  '';

  cacheConfig = extra: ''
    cache {
      # 2 queries with no gap of 1h make a name popular; refreshed at 20% TTL left
      prefetch 2 1h 20%
      serve_stale
      ${extra}
    }
  '';

  popularNames = lib.pipe ./dns-popular-names.txt [
    builtins.readFile
    (lib.splitString "\n")
    (map (line: lib.trim (lib.head (lib.splitString "#" line))))
    (lib.filter (name: name != ""))
  ];

  # The cache key includes the DO bit, so each name is warmed with and without it
  warmQueries = pkgs.writeText "dns-warm-queries" (
    lib.concatMapStrings (q: "${q.dnssec}${q.name} ${q.type}\n") (
      lib.cartesianProduct {
        dnssec = [
          ""
          "+dnssec "
        ];
        name = lib.concatMap (zone: [
          zone
          "www.${zone}"
        ]) popularNames;
        type = [
          "A"
          "AAAA"
          "HTTPS"
        ];
      }
    )
  );

  # Separate SOCKS ports never share circuits
  torPaths = lib.genList (i: {
    name = "dnscrypt-tor-${toString i}";
    socks = ports.dns-tor-socks + i;
    listen = "127.0.0.1:${toString (ports.dns-tor-doh + i)}";
  }) 3;

  # DoH stamps without pinned addresses: Tor resolves the hosts at its exits
  dohServers = {
    cloudflare-onion = "sdns://AgAAAAAAAAAAAAA-ZG5zNHRvcnBubGZzMmlmdXoyczJ5ZjNmYzdyZG1zYmhtNnJ3NzVldWozNXBhYzZhcDI1emdxYWQub25pb24KL2Rucy1xdWVyeQ";
    quad9 = "sdns://AgAAAAAAAAAAAAANZG5zLnF1YWQ5Lm5ldAovZG5zLXF1ZXJ5";
    mullvad = "sdns://AgAAAAAAAAAAAAAPZG5zLm11bGx2YWQubmV0Ci9kbnMtcXVlcnk";
  };

  dnscryptConfig =
    path:
    (pkgs.formats.toml { }).generate "${path.name}.toml" {
      listen_addresses = [ path.listen ];
      proxy = "socks5://127.0.0.1:${toString path.socks}";
      force_tcp = true;
      server_names = lib.attrNames dohServers;
      lb_strategy = "random";
      # A fresh onion circuit outlasts the 5s default
      timeout = 10000;
      # Minutes, and the minimum; also when a server that failed its probe is retried
      cert_refresh_delay = 60;
      # The stamps carry no properties to filter on
      require_dnssec = false;
      require_nolog = false;
      require_nofilter = false;
      # Tor's own bootstrap stands in for the connectivity probe
      netprobe_timeout = 0;
      static = lib.mapAttrs (_: stamp: { inherit stamp; }) dohServers;
    };
in
lib.mkIf cfg.nginx {
  users.users.coredns = {
    isSystemUser = true;
    uid = data.uids.coredns;
    group = "coredns";
    extraGroups = [ "certreaders" ];
  };
  users.groups.coredns = {
    gid = data.gids.coredns;
  };

  services.coredns.enable = true;
  services.coredns.config = ''
    ${hostname} {
      file ${zoneFile}
      ${metrics}
    }

    # Tor paths in order, then Cloudflare directly while all of them are down.
    # Health checks time out after a fixed 1s; dnscrypt-proxy's cache answers them
    dns://.:53 {
      forward . ${lib.concatMapStringsSep " " (p: p.listen) torPaths} tls://1.1.1.1 tls://1.0.0.1 {
        tls_servername cloudflare-dns.com
        policy sequential
        # An uncached lookup over Tor takes 1-2s, too close to the 2s default
        read_timeout 4s
        # A dead path costs every query a timeout until it is marked down
        max_fails 1
      }
      ${cacheConfig ""}
      ${metrics}
    }

    # Everyone asks for these, so they skip Tor. dns-warm reads them every minute, so
    # prefetch refreshes them on TTL schedule; other subdomains are fetched on our lookups
    ${lib.concatStringsSep " " popularNames} {
      forward . tls://1.1.1.1 tls://1.0.0.1 {
        tls_servername cloudflare-dns.com
      }
      ${cacheConfig ''
        # A 15min TTL floor caps upstream refreshes; CDNs keep old IPs serving that long
        success 9984 3600 900
        denial 9984 3600 900
      ''}
      ${metrics}
    }

    tls://.:853 {
      tls /var/lib/acme/${hostname}/fullchain.pem /var/lib/acme/${hostname}/key.pem
      forward . dns://127.0.0.1:53
    }

    https://.:${toString ports.coredns-https} {
      forward . dns://127.0.0.1:53
    }
  '';
  # networking.networkmanager.insertNameservers = [ "127.0.0.1" ];

  services.tor = {
    enable = true;
    client.enable = true;
    # Replaces the client's default 9050
    settings.SOCKSPort = lib.mkForce (
      map (p: {
        addr = "127.0.0.1";
        port = p.socks;
        # Each resolver host gets its own circuit too
        IsolateDestAddr = true;
      }) torPaths
    );
  };

  # Prefetch fires on the 1st hit in the last 20% of a TTL, 180s for the 15min floor;
  # warming well within that keeps refreshes off our lookups
  systemd.timers.dns-warm = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnActiveSec = "1min";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
  systemd.services = {
    dns-warm = {
      description = "Keep popular names in the CoreDNS cache";
      after = [ "coredns.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe (
          pkgs.writeShellApplication {
            name = "dns-warm";
            runtimeInputs = [
              pkgs.dig
              pkgs.coreutils
              pkgs.gnugrep
            ];
            text = ''
              failed=$(shuf ${warmQueries} \
                | dig @127.0.0.1 +noall +comments +tries=1 +time=5 -f - 2>&1 \
                | grep -c -E 'communications error|status: SERVFAIL' || true)
              if [ "$failed" != 0 ]; then
                echo "$failed of $(wc -l < ${warmQueries}) queries failed"
                exit 1
              fi
            '';
          }
        );
        DynamicUser = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  }
  // lib.listToAttrs (
    map (
      p:
      lib.nameValuePair p.name {
        description = "DoH over Tor for CoreDNS (${p.listen})";
        wantedBy = [ "coredns.service" ];
        before = [ "coredns.service" ];
        after = [ "tor.service" ];
        # It retries an unreachable SOCKS port itself; requires would leave it dead after a failed tor start
        wants = [ "tor.service" ];
        serviceConfig = {
          ExecStart = "${lib.getExe pkgs.dnscrypt-proxy} -config ${dnscryptConfig p}";
          DynamicUser = true;
          Restart = "on-failure";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          NoNewPrivileges = true;
        };
      }
    ) torPaths
  );
}
