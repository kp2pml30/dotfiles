{
  config,
  lib,
  pkgs,
  data,
  ...
}:
let
  cfg = config.kp2pml30.server;
  host = config.kp2pml30.short-hostname;
  canaries = data.network.canaries;
  inherit (canaries) zone honeypot key-file;
  honeypotFqdn = "${honeypot}.${zone}";
  # Set in dotfiles-private data/network.toml once the container enrolls; the name answers NXDOMAIN until then
  honeypotAddress = data.network.tailnet.${honeypot} or null;
  plantedKeys = lib.filterAttrs (
    name: _: lib.hasPrefix "canary-" name && name != "canary-honeypot-host"
  ) data.ssh-keys;
  iface = "ve-${honeypot}";
  hostKey = "/etc/ssh/ssh_host_ed25519_key";

  # Units and store paths are readable by anyone on the box, so nothing there says what this is
  hooksBase =
    if cfg.hooks then
      "http://127.0.0.1:${toString cfg.ports.hooks}"
    else
      "https://${data.network.addresses.hooks.fqdn}";

  journalAlert = pkgs.writers.writePython3Bin "journal-alert" {
    flakeIgnore = [
      "E501"
      "W191"
      "E101"
    ];
  } (builtins.readFile ./journal-alert.py);

  watcher =
    kind: settings:
    let
      configFile = pkgs.writeText "journal-alert-${kind}.json" (
        builtins.toJSON (
          {
            inherit kind host;
            urls = map (to: "${hooksBase}/journal-alert/${to}") [
              "violet"
              "owner"
            ];
          }
          // removeAttrs settings [ "after" ]
        )
      );
    in
    {
      description = "Journal alerts (${kind})";
      wantedBy = [ "multi-user.target" ];
      after = [ "decrypt-secrets.service" ] ++ settings.after or [ ];
      requires = [ "decrypt-secrets.service" ];
      path = [ config.systemd.package ];
      serviceConfig = {
        # Root without capabilities still owns the journal files, the container's included
        ExecStart = "${lib.getExe journalAlert} --token-file=%d/token ${configFile}";
        LoadCredential = "token:/run/secrets/hooks/journal-alert.token";
        Restart = "always";
        RestartSec = 10;

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
        UMask = "0077";
      };
    };

  # First in the file: ssh keeps the first value of each option, so a later `Host *` can't override these
  sshConfig = ''
    Host ${honeypot}
    	HostName ${honeypotFqdn}
    	User ${canaries.user}
    	IdentityFile ~/.ssh/${key-file}
    	IdentitiesOnly yes

  '';
  knownHost = "${honeypotFqdn} ${lib.concatStringsSep " " (lib.take 2 (lib.splitString " " data.ssh-keys.canary-honeypot-host))}";

  # Runs as the home's owner, so links they placed can't redirect root's writes; the ssh key comes on
  # stdin, the aws credentials on fd 3
  configureHome = pkgs.writeShellApplication {
    name = "ssh-client-config-home";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
    ];
    text = ''
      ssh=$1/.ssh
      umask 077
      mkdir -p "$ssh"
      tmp=$(mktemp "$ssh/.tmp.XXXXXX")
      trap 'rm -f "$tmp"' EXIT

      cat > "$tmp"
      mv -fT "$tmp" "$ssh/${key-file}"
      tmp=$(mktemp "$ssh/.tmp.XXXXXX")
      echo ${lib.escapeShellArg data.ssh-keys."canary-${host}"} > "$tmp"
      chmod 0644 "$tmp"
      mv -fT "$tmp" "$ssh/${key-file}.pub"
      touch -h -d ${lib.escapeShellArg canaries.planted-at} "$ssh/${key-file}" "$ssh/${key-file}.pub"

      # A config or known_hosts that is a link belongs to its manager
      if [[ -L $ssh/config ]]; then
        echo "<4>$ssh/config is a link, left alone" >&2
      elif ! grep -qx ${lib.escapeShellArg "Host ${honeypot}"} "$ssh/config" 2>/dev/null; then
        tmp=$(mktemp "$ssh/.tmp.XXXXXX")
        printf '%s' ${lib.escapeShellArg sshConfig} > "$tmp"
        cat "$ssh/config" >> "$tmp" 2>/dev/null || true
        chmod 0600 "$tmp"
        mv -fT "$tmp" "$ssh/config"
      fi
      if [[ -L $ssh/known_hosts ]]; then
        echo "<4>$ssh/known_hosts is a link, left alone" >&2
      elif ! grep -qxF ${lib.escapeShellArg knownHost} "$ssh/known_hosts" 2>/dev/null; then
        echo ${lib.escapeShellArg knownHost} >> "$ssh/known_hosts"
      fi

      # Opening it trips the read watch, so one already there is never looked at
      aws=$1/.aws
      if [[ ! -e $aws/credentials && ! -L $aws/credentials ]]; then
        mkdir -p "$aws"
        tmp=$(mktemp "$aws/.tmp.XXXXXX")
        cat <&3 > "$tmp"
        mv -fT "$tmp" "$aws/credentials"
        touch -h -d ${lib.escapeShellArg canaries.planted-at} "$aws/credentials"
      fi
    '';
  };

  configure = pkgs.writeShellApplication {
    name = "ssh-client-config";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      for home in /root ${lib.escapeShellArg "/home/${cfg.username}"}; do
        [[ -d $home && ! -L $home ]] || continue
        setpriv --reuid="$(stat -c %u "$home")" --regid="$(stat -c %g "$home")" --init-groups \
          ${lib.getExe configureHome} "$home" < /run/secrets/keys/client-ssh-${host} 3< /run/secrets/keys/client-aws
      done
    '';
  };

  # The rules live in a secret: a store path would show any user which file is watched
  auditRules = "/run/secrets/keys/client-audit-rules";
  auditctl = lib.getExe' pkgs.audit "auditctl";
  # One rule at a time: `-R` stops at the first failing line, say a missing directory, and this
  # auditctl takes neither -c nor -i with it
  loadAuditRules = pkgs.writeShellScript "audit-rules-client-load" ''
    failed=0
    while read -r flag args; do
      [[ $flag == -w ]] || continue
      # shellcheck disable=SC2086
      ${auditctl} -w $args || failed=1
    done < ${auditRules}
    exit "$failed"
  '';
  # Each `-w <args>` line is deleted as `-W <args>`; a rule that isn't loaded is no error here
  unloadAuditRules = pkgs.writeShellScript "audit-rules-client-unload" ''
    while read -r flag args; do
      [[ $flag == -w ]] || continue
      # shellcheck disable=SC2086
      ${auditctl} -W $args > /dev/null 2>&1 || true
    done < ${auditRules}
  '';

  nameservers = ''
    @ IN NS dns.${cfg.hostname}.
    @ IN NS dns2.${cfg.hostname}.
  '';
  zoneFile = pkgs.writeText "${zone}.zone" ''
    $ORIGIN ${zone}.
    $TTL 60
    @ IN SOA dns.${cfg.hostname}. admin.${cfg.hostname}. ( 1 3600 600 604800 60 )
    ${nameservers}
    ${lib.optionalString (honeypotAddress != null) "${honeypot} IN AAAA ${honeypotAddress}"}
  '';

  fakeShell = pkgs.writeShellScript "rbash" ''
    if [[ -n ''${SSH_ORIGINAL_COMMAND:-} ]]; then
      printf -- '-rbash: %s: restricted\n' "''${SSH_ORIGINAL_COMMAND%% *}" >&2
      exit 126
    fi
    while IFS= read -r -t 600 -p "$USER@${honeypot}:~$ " line; do
      read -r cmd _ <<< "$line"
      case $cmd in
        "") ;;
        exit | logout) exit 0 ;;
        *) printf -- '-rbash: %s: restricted\n' "$cmd" ;;
      esac
    done
    echo
  '';
in
{
  options.kp2pml30.server.canaries = {
    plant = lib.mkEnableOption "the decoy ssh key, config and known_hosts leading to the honeypot, in root's and the admin's homes, with an alerting watcher";
    honeypot = lib.mkEnableOption "the tailnet-only ssh honeypot container and its watcher";
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.canaries.plant {
      assertions = [
        {
          assertion = data.ssh-keys ? "canary-${host}";
          message = "canaries: dotfiles-private data/ssh-keys.toml has no canary-${host}, nor secrets/data/keys/client-ssh-${host} its private half";
        }
      ];
      systemd.services.ssh-client-config = {
        description = "Configure ssh clients";
        wantedBy = [ "multi-user.target" ];
        after = [ "decrypt-secrets.service" ];
        requires = [ "decrypt-secrets.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = lib.getExe configure;
        };
      };

      # Kernel audit records reach the journal over its audit socket; auditd isn't needed
      security.audit.enable = true;
      systemd.services.audit-rules-client = {
        description = "Load client audit rules";
        wantedBy = [ "multi-user.target" ];
        # Loaded once the files exist, so planting them is not itself a read; NixOS's own rule
        # reload starts with -D, which wipes these, so they follow its restarts
        after = [
          "ssh-client-config.service"
          "audit-rules-nixos.service"
        ];
        requires = [ "ssh-client-config.service" ];
        partOf = [ "audit-rules-nixos.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStartPre = unloadAuditRules;
          ExecStart = loadAuditRules;
          ExecStop = unloadAuditRules;
        };
      };
      systemd.services.journal-alert-audit = watcher "audit" {
        keys = lib.genAttrs' [ "root" cfg.username ] (
          owner: lib.nameValuePair "${canaries.read-key}-${owner}" "watch ${owner}"
        );
        journal = [ "_TRANSPORT=audit" ];
      };
    })

    # The zone is served wherever CoreDNS runs: vdsina, the kp2pml30.moe nameserver
    (lib.mkIf (cfg.canaries.plant && config.services.coredns.enable) {
      assertions = [
        {
          assertion = lib.hasSuffix ".${cfg.hostname}" zone;
          message = "canaries: zone ${zone} must sit under ${cfg.hostname}, which delegates it";
        }
      ];
      kp2pml30.server.zoneExtraRecords =
        builtins.replaceStrings [ "@" ] [ (lib.removeSuffix ".${cfg.hostname}" zone) ]
          nameservers;
      services.coredns.config = ''
        ${zone} {
          file ${zoneFile}
          log
          prometheus 127.0.0.1:${toString cfg.ports.coredns-metrics}
        }
      '';
      systemd.services.journal-alert-dns = watcher "dns" {
        inherit zone;
        names.${honeypotFqdn} = "ssh config entry";
        journal = [ "--unit=coredns.service" ];
      };
    })

    (lib.mkIf cfg.canaries.honeypot (
      lib.mkMerge [
        (import ./isolated-container.nix { inherit lib iface; })
        {
          # Its own tailnet node, enrolled once by hand with a `--tags <canaries.tag>` key in a file:
          # nixos-container run <canaries.honeypot> -- tailscale login --login-server=https://wg.kp2pml30.moe --auth-key=file:<path>
          containers.${honeypot} = {
            autoStart = true;
            privateNetwork = true;
            hostAddress = "10.233.1.1";
            localAddress = "10.233.1.2";
            enableTun = true;
            bindMounts.${hostKey} = {
              hostPath = "/run/secrets/keys/client-ssh-host";
              isReadOnly = true;
            };

            config =
              { config, ... }:
              {
                system.stateVersion = "26.11";

                networking.useHostResolvConf = false;
                networking.nameservers = [
                  "1.1.1.1"
                  "9.9.9.9"
                ];

                services.tailscale = {
                  enable = true;
                  openFirewall = true;
                  extraSetFlags = [ "--accept-dns=false" ];
                };
                networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [
                  22
                ];

                services.openssh = {
                  enable = true;
                  openFirewall = false;
                  # One sshd.service the watcher follows, not a unit per connection
                  startWhenNeeded = false;
                  hostKeys = [
                    {
                      path = hostKey;
                      type = "ed25519";
                    }
                  ];
                  settings = {
                    PasswordAuthentication = true;
                    KbdInteractiveAuthentication = false;
                    PermitRootLogin = "no";
                    AllowUsers = [
                      "admin"
                      canaries.user
                    ];
                    # Logs every connection, and the key's fingerprint on login
                    LogLevel = "VERBOSE";
                    ForceCommand = toString fakeShell;
                    DisableForwarding = true;
                    PermitUserRC = false;
                  };
                };

                users.users.admin = {
                  isNormalUser = true;
                  # "admin"
                  hashedPassword = "$y$j9T$QaRsUEna0YbhOUhVbEEEw1$AcSRi9HCSxIu/0JCL6w6y.LXwz7Zev6gF0bH/ouO2nA";
                };
                users.users.${canaries.user} = {
                  isNormalUser = true;
                  openssh.authorizedKeys.keys = lib.attrValues plantedKeys;
                };
              };
          };

          systemd.services."container@${honeypot}" = {
            after = [ "decrypt-secrets.service" ];
            requires = [ "decrypt-secrets.service" ];
          };

          systemd.services.journal-alert-sshd = watcher "sshd" {
            keys = lib.mapAttrs' (
              name: key: lib.nameValuePair key "key from ${lib.removePrefix "canary-" name}"
            ) plantedKeys;
            journal = [
              "--directory=/var/lib/nixos-containers/${honeypot}/var/log/journal"
              "--unit=sshd.service"
            ];
            after = [ "container@${honeypot}.service" ];
          };
        }
      ]
    ))
  ];
}
