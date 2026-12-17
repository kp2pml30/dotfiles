{
  config,
  lib,
  pkgs,
  data,
  inputs,
  ...
}:
let
  cfg = config.kp2pml30.server;
  ports = cfg.ports;
  inherit (data.network.addresses.zulip) fqdn;
  mailHost = "mail.${data.mail.domain}";
  # submissions lets the login use no other sender
  sender = "noreply@${data.mail.domain}";

  network = "zulip";
  iface = "br-zulip";
  subnet = "10.233.2.0/24";
  gateway = "10.233.2.1";

  stateDir = "/var/lib/zulip";
  secretsDir = "${stateDir}/secrets";
  passwords = [
    "postgres"
    "memcached"
    "rabbitmq"
    "redis"
  ];
  secretPath = name: "/run/secrets/zulip__${name}_password";
  mountSecret = name: "${secretsDir}/${name}:${secretPath name}:ro";
  uploadLimitMb = 100;
  backupDays = 14;

  # The release's own compose.yaml names its images, some by floating tags such as redis:alpine;
  # docker-library's manifests resolve those to exact versions, so flake.lock decides their upgrades
  images = lib.pipe "${inputs.docker-zulip}/compose.yaml" [
    builtins.readFile
    (lib.splitString "\n")
    (map (builtins.match ''[[:space:]]*image: "([^":]+):([^"]+)"''))
    (lib.filter (m: m != null))
    (map (m: lib.nameValuePair (lib.head m) "${lib.head m}:${exactTag (lib.head m) (lib.last m)}"))
    lib.listToAttrs
  ];
  exactTag =
    name: tag:
    let
      manifest = "${inputs.docker-official-images}/library/${name}";
      aliases = lib.pipe manifest [
        builtins.readFile
        (lib.splitString "\n")
        (lib.filter (lib.hasPrefix "Tags: "))
        (map (line: lib.splitString ", " (lib.removePrefix "Tags: " line)))
        (lib.findFirst (lib.elem tag) [ tag ])
      ];
    in
    # Only official images have no namespace; a retired tag has no manifest entry and no longer moves
    if lib.hasInfix "/" name then tag else lib.head aliases;

  postgresqlPort = config.services.postgresql.settings.port;
  # Dictionaries of Zulip's full-text search
  searchData = pkgs.runCommand "zulip-tsearch-data" { } ''
    dir=$out/share/postgresql/tsearch_data
    mkdir -p "$dir"
    ln -s ${pkgs.hunspellDicts.en_US}/share/hunspell/en_US.aff "$dir/en_us.affix"
    ln -s ${pkgs.hunspellDicts.en_US}/share/hunspell/en_US.dic "$dir/en_us.dict"
    cp ${./zulip_english.stop} "$dir/zulip_english.stop"
  '';
  # Zulip's migrations do the rest
  databaseSetup = pkgs.writeText "zulip-database-setup.sql" ''
    \set ON_ERROR_STOP on
    \set password `cat "$CREDENTIALS_DIRECTORY/password"`
    SELECT 'CREATE ROLE zulip LOGIN'
      WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'zulip') \gexec
    ALTER ROLE zulip PASSWORD :'password';
    ALTER ROLE zulip SET search_path TO zulip, public;
    SELECT $$CREATE DATABASE zulip OWNER zulip TEMPLATE template0
      ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C.UTF-8'$$
      WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'zulip') \gexec
    \connect zulip
    CREATE SCHEMA IF NOT EXISTS zulip AUTHORIZATION zulip;
  '';

  # The image's own pg_dump refuses newer servers, and Zulip picks the client by major version.
  # It carries its closure, so that the container does not see the host's store
  postgresql = config.services.postgresql.package;
  databaseClient = pkgs.runCommand "zulip-postgresql-client" { } ''
    mkdir -p $out/bin $out/store
    xargs cp -at $out/store <${pkgs.closureInfo { rootPaths = [ postgresql ]; }}/store-paths
    for tool in pg_dump pg_isready pg_restore psql; do
      ln -s ${postgresql}/bin/$tool $out/bin/
    done
  '';

  containers = {
    zulip-memcached = {
      image = images.memcached;
      environment = {
        SASL_CONF_PATH = "/home/memcache/memcached.conf";
        MEMCACHED_SASL_PWDB = "/home/memcache/memcached-sasl-db";
      };
      volumes = [ (mountSecret "memcached") ];
      cmd = [
        "sh"
        "-euc"
        ''
          echo 'mech_list: plain' >"$SASL_CONF_PATH"
          for host in "$HOSTNAME" localhost; do
            echo "zulip@$host:$(cat ${secretPath "memcached"})"
          done >"$MEMCACHED_SASL_PWDB"
          exec memcached -S
        ''
      ];
    };

    zulip-rabbitmq = {
      image = images.rabbitmq;
      volumes = [
        (mountSecret "rabbitmq")
        "${stateDir}/rabbitmq:/var/lib/rabbitmq"
      ];
      cmd = [
        "sh"
        "-euc"
        ''
          {
            echo 'default_user = zulip'
            echo "default_pass = $(cat ${secretPath "rabbitmq"})"
          } >>/etc/rabbitmq/rabbitmq.conf
          exec docker-entrypoint.sh rabbitmq-server
        ''
      ];
    };

    zulip-redis = {
      image = images.redis;
      volumes = [
        (mountSecret "redis")
        "${stateDir}/redis:/data"
      ];
      cmd = [
        "sh"
        "-euc"
        ''exec docker-entrypoint.sh --requirepass "$(cat ${secretPath "redis"})"''
      ];
    };

    zulip = {
      image = images."ghcr.io/zulip/zulip-server";
      dependsOn = [
        "zulip-memcached"
        "zulip-rabbitmq"
        "zulip-redis"
      ];
      ports = [ "127.0.0.1:${toString ports.zulip}:80" ];
      environment = {
        SETTING_EXTERNAL_HOST = fqdn;
        # Some mails show it as From, but their envelope sender is still noreply
        SETTING_ZULIP_ADMINISTRATOR = "zulip-admin@${data.mail.domain}";
        TRUST_GATEWAY_IP = "True";

        SETTING_REMOTE_POSTGRES_HOST = gateway;
        SETTING_REMOTE_POSTGRES_PORT = toString postgresqlPort;
        SETTING_MEMCACHED_LOCATION = "zulip-memcached:11211";
        SETTING_RABBITMQ_HOST = "zulip-rabbitmq";
        SETTING_REDIS_HOST = "zulip-redis";

        SETTING_EMAIL_HOST = mailHost;
        SETTING_EMAIL_HOST_USER = sender;
        SETTING_EMAIL_PORT = "465";
        SETTING_EMAIL_USE_SSL = "True";
        SETTING_NOREPLY_EMAIL_ADDRESS = sender;
        SETTING_SERVER_EMAIL = sender;
        SETTING_ADD_TOKENS_TO_NOREPLY_ADDRESS = "False";

        # Needs `manage.py register_server` once; phones get end-to-end encrypted payloads
        SETTING_ZULIP_SERVICE_PUSH_NOTIFICATIONS = "True";
        SETTING_ZULIP_SERVICE_SUBMIT_USAGE_STATISTICS = "False";

        SETTING_MAX_FILE_UPLOAD_SIZE = toString uploadLimitMb;
        # vdsina's TLS terminator hides client addresses, so per-IP limits are shared by everyone
        SETTING_RATE_LIMITING_RULES = ''{"api_by_ip": [(60, 1000)], "sends_email_by_ip": [(86400, 100)]}'';
        # To save RAM: threads instead of a process per queue, and not a web worker per core
        CONFIG_application_server__queue_workers_multiprocess = "false";
        CONFIG_application_server__uwsgi_processes = "3";
      };
      volumes = map mountSecret passwords ++ [
        "/run/secrets/mail/noreply.pass:${secretPath "email"}:ro"
        "${stateDir}/data:/data"
        "${databaseClient}/store:/nix/store:ro"
        "${databaseClient}/bin:/usr/lib/postgresql/${lib.versions.major postgresql.version}/bin:ro"
      ];
      extraOptions = [
        "--add-host=${mailHost}:${gateway}"
        "--ulimit=nofile=1000000:1048576"
      ];
    };
  };
in
lib.mkMerge [
  (lib.mkIf cfg.zulip (
    lib.mkMerge [
      (import ./isolated-container.nix {
        inherit lib iface;
        nat = false;
        hostPorts = [
          465
          postgresqlPort
        ];
      })
      {
        assertions = [
          {
            assertion = cfg.tunnel == "host";
            message = "zulip is served to vdsina over the tunnel";
          }
        ];

        virtualisation.oci-containers = {
          backend = "docker";
          containers = lib.mapAttrs (
            name: c:
            c
            // {
              hostname = name;
              networks = [ network ];
              # The host's resolvers are out of reach
              extraOptions = (c.extraOptions or [ ]) ++ [
                "--dns=1.1.1.1"
                "--dns=9.9.9.9"
              ];
            }
          ) containers;
        };

        networking.firewall.interfaces.${iface}.allowedTCPPorts = [
          465
          postgresqlPort
        ];

        services.postgresql = {
          enable = true;
          extensions = [ searchData ];
          # The proxy's own user is no role, so containers fail peer authentication as anyone else
          authentication = ''
            local zulip zulip scram-sha-256
            local all   zulip reject
          '';
        };

        systemd.sockets.zulip-postgresql-proxy = {
          description = "PostgreSQL for Zulip's containers";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "${gateway}:${toString postgresqlPort}" ];
          # Docker creates the bridge later
          socketConfig.FreeBind = true;
        };

        systemd.services = {
          zulip-postgresql-proxy = {
            description = "PostgreSQL for Zulip's containers";
            serviceConfig = {
              # Zulip must not use up the connections of others, 100 in total
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --connections-max=50 /run/postgresql/.s.PGSQL.${toString postgresqlPort}";
              DynamicUser = true;
              PrivateNetwork = true;
            };
          };

          zulip-database-setup = {
            description = "Zulip's database and its role";
            wantedBy = [ "multi-user.target" ];
            requires = [
              "postgresql.target"
              "zulip-setup.service"
            ];
            after = [
              "postgresql.target"
              "zulip-setup.service"
            ];
            path = [ config.services.postgresql.finalPackage ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              User = "postgres";
              LoadCredential = "password:${secretsDir}/postgres";
            };
            script = "psql -X -d postgres -f ${databaseSetup}";
          };

          zulip-setup = {
            description = "Zulip's docker network and internal passwords";
            requires = [ "docker.service" ];
            after = [ "docker.service" ];
            path = [ config.virtualisation.docker.package ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            # Machine-local passwords: nothing else needs them. memcached reads its own unprivileged,
            # the parent directory keeps the host's users out
            script = ''
              set -o pipefail
              install -d -m 0700 ${stateDir} ${secretsDir}
              for name in ${toString passwords}; do
                f=${secretsDir}/$name
                if [ ! -s "$f" ]; then
                  head -c 32 /dev/urandom | od -An -vtx1 | tr -d ' \n' >"$f.tmp"
                  chmod 0444 "$f.tmp"
                  mv "$f.tmp" "$f"
                fi
              done
              docker network inspect ${network} >/dev/null 2>&1 || docker network create \
                --subnet=${subnet} --gateway=${gateway} \
                --opt com.docker.network.bridge.name=${iface} ${network}
            '';
          };

          zulip-prune-backups = {
            description = "Delete old Zulip database dumps while new ones are good";
            # An hour after Zulip's own cron, which dumps daily and never prunes
            startAt = "*-*-* 04:30:00 UTC";
            path = [ config.virtualisation.docker.package ];
            serviceConfig.Type = "oneshot";
            # A dump that failed halfway is left under its final name, so read the newest in full
            script = ''
              set -o pipefail
              cd ${stateDir}/data/backups
              newest=$(find . -name 'backup-*.sql' -mtime -2 -printf '%T@ %f\n' | sort -n | tail -n 1 | cut -d' ' -f2)
              if [ -z "$newest" ]; then
                echo "no dump in the last 2 days" >&2
                exit 1
              fi
              docker exec zulip pg_restore -f /dev/null "/data/backups/$newest"
              find . -name 'backup-*.sql' -mtime +${toString backupDays} -delete
            '';
          };
        }
        // lib.mapAttrs' (
          name: _:
          lib.nameValuePair "docker-${name}" {
            requires = [ "zulip-setup.service" ];
            after = [ "zulip-setup.service" ];
            # Outlasts a registry outage, or an image published after its tag
            serviceConfig.RestartSec = 30;
          }
        ) (removeAttrs containers [ "zulip" ])
        // {
          docker-zulip = {
            requires = [
              "zulip-setup.service"
              "decrypt-secrets.service"
            ];
            # Not required: Zulip reconnects by itself when PostgreSQL restarts
            wants = [ "zulip-database-setup.service" ];
            after = [
              "zulip-setup.service"
              "zulip-database-setup.service"
              "decrypt-secrets.service"
            ];
            serviceConfig.RestartSec = 30;
          };
        };

        services.nginx.virtualHosts.${fqdn}.locations."/" = {
          proxyPass = "http://127.0.0.1:${toString ports.zulip}";
          recommendedProxySettings = false;
          # TLS ends on vdsina, so $scheme is always http here; events are long-polled
          extraConfig = ''
            proxy_http_version 1.1;
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto https;
            proxy_buffering off;
            proxy_request_buffering off;
            proxy_read_timeout 20m;
            client_max_body_size ${toString (uploadLimitMb + 10)}m;
          '';
        };
      }
    ]
  ))

  (lib.mkIf cfg.zulip-relay {
    assertions = [
      {
        assertion = !cfg.zulip && cfg.tunnel == "relay";
        message = "zulip-relay forwards to nanopi-m5's zulip through the tunnel";
      }
    ];
    kp2pml30.server.ingress.forward = [ fqdn ];
    # Only the TLS terminator connects from here
    services.nginx.virtualHosts.${fqdn}.locations."/".extraConfig = ''
      if ($remote_addr != 127.0.0.1) {
        return 301 https://$host$request_uri;
      }
      proxy_buffering off;
      proxy_read_timeout 20m;
    '';
  })
]
