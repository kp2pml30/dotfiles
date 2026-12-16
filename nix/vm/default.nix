{
  config,
  pkgs,
  lib,
  inputs,
  data,
  ...
}:
let
  cfg = config.kp2pml30;
  vmLib = import ./lib.nix;
  perVm = f: lib.mapAttrs' (name: vm: f name (vmLib name) vm) cfg.vms;
  guestConfig = name: inputs.self.nixosConfigurations.${name}.config;
  builderUsers = map (name: (vmLib name).builderUser) (builtins.attrNames cfg.vms);
  # Guests whose workload homes admit gid vm-homes, so this host's nix-daemon client can check
  # GC roots in them on the shared mount
  traversing = lib.filter (
    name: ((guestConfig name).services.ya-coder-executor.homesGroup or null) != null
  ) (builtins.attrNames cfg.vms);
  # Guests on the tailnet take their pre-auth key from this host's secrets
  tailnet = lib.filter (name: (guestConfig name).kp2pml30.headscale-client.enable or false) (
    builtins.attrNames cfg.vms
  );

  startMem = name: (guestConfig name).kp2pml30.vm.startMem;
  ballooned = lib.filter (name: startMem name != null) (builtins.attrNames cfg.vms);
  # microvm.nix has no initialBalloonMem for qemu, and its microvm-balloon ignores QMP errors
  ram = pkgs.writers.writePython3Bin "vm-ram" {
    flakeIgnore = [
      "E501"
      "W191"
      "E101"
      # ruff-format breaks lines there
      "W503"
    ];
  } (builtins.readFile ./ram.py);
  ramCommand =
    command: name:
    let
      guest = guestConfig name;
    in
    lib.escapeShellArgs [
      (lib.getExe ram)
      command
      "--dir"
      "${config.microvm.stateDir}/${name}"
      "--qmp"
      guest.microvm.socket
      "--min"
      guest.kp2pml30.vm.minMem
      "--start"
      (startMem name)
      "--max"
      guest.kp2pml30.vm.mem
    ];

  # Egress filtering for `isolate`: the firewall owns 1 static chain per VM, and the VM's
  # unit jumps to it from its own cgroup, which xt_cgroup resolves only while it exists
  isolated = lib.attrNames (lib.filterAttrs (_: vm: vm.isolate) cfg.vms);
  egressChain = name: "vmeg-${name}";
  families = [
    {
      cmd = "${config.networking.firewall.package}/bin/iptables";
      loopback = "127.0.0.0/8";
      blocked = [
        "10.0.0.0/8"
        "100.64.0.0/10"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
      ];
    }
    {
      cmd = "${config.networking.firewall.package}/bin/ip6tables";
      loopback = "::1/128";
      blocked = [
        "fc00::/7"
        "fe80::/10"
      ];
    }
  ];
  forFamilies = f: lib.concatMapStrings f families;
  egressRules =
    name:
    forFamilies (
      f:
      let
        chain = egressChain name;
      in
      ''
        ${f.cmd} -w -N ${chain} 2>/dev/null || ${f.cmd} -w -F ${chain}
        # replies on the forwarded sshd port
        ${f.cmd} -w -A ${chain} -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
        # the builder's sshd and the host resolver
        ${f.cmd} -w -A ${chain} -d ${f.loopback} -p tcp -m multiport --dports 22,53 -j RETURN
        ${f.cmd} -w -A ${chain} -d ${f.loopback} -p udp --dport 53 -j RETURN
      ''
      + lib.concatMapStrings (net: ''
        ${f.cmd} -w -A ${chain} -d ${net} -j REJECT
      '') ([ f.loopback ] ++ f.blocked)
    );
  # `-D` resolves the cgroup path too, so a jump left from a crash stays; it matches nothing
  egressJump =
    op: name:
    "set -e\n"
    + forFamilies (f: ''
      ${f.cmd} -w ${op} vm-egress -m cgroup --path system.slice/system-microvm.slice/microvm@${name}.service -j ${egressChain name}${
        lib.optionalString (op == "-D") " || true"
      }
    '');
in
{
  imports = [ inputs.microvm.nixosModules.host ];

  options.kp2pml30.vms = lib.mkOption {
    default = { };
    description = ''
      MicroVM guests that share this host's /nix/store read-only and build
      through this host's nix-daemon. Each entry needs a matching
      `nixosConfigurations.<name>` importing ./guest.nix; sizing lives there,
      since microvm.nix reads the guest config out of the flake.
    '';
    type = lib.types.attrsOf (
      lib.types.submodule {
        options.autostart = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Start with the host.";
        };
        options.restartIfChanged = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Restart the guest when a host rebuild changes it, ending whatever runs inside.";
        };
        options.isolate = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Keep the guest off the host's loopback (except the builder's sshd and DNS),
            private ranges and the tailnet. slirp otherwise lets it reach all of them as
            the host itself, e.g. a mail server trusting 127.0.0.0/8.
          '';
        };
      }
    );
  };

  config = lib.mkIf (cfg.vms != { }) {
    microvm.host.enable = true;
    microvm.vms = lib.mapAttrs (_: vm: {
      flake = inputs.self;
      inherit (vm) autostart restartIfChanged;
    }) cfg.vms;

    # Without these the host would collect the closure of a running guest.
    # findRoots only resolves gcroot symlink -> symlink -> store path, so each
    # of microvm.nix's per-VM `current`/`booted` links needs its own entry; a
    # single link to the state dir would be dropped as a non-symlink target.
    systemd.tmpfiles.rules = [
      "d /nix/var/nix/gcroots/microvms 0755 root root -"
    ]
    ++ lib.concatMap (name: [
      # virtiofsd needs the share source; `-` leaves an existing one as it is
      "d ${(vmLib name).workDir} - - - -"
      "L+ /nix/var/nix/gcroots/microvms/${name}-current - - - - ${config.microvm.stateDir}/${name}/current"
      "L+ /nix/var/nix/gcroots/microvms/${name}-booted - - - - ${config.microvm.stateDir}/${name}/booted"
    ]) (builtins.attrNames cfg.vms);

    assertions =
      map (name: {
        assertion = lib.stringLength (egressChain name) <= 28;
        message = "kp2pml30.vms.${name}: name too long for its iptables chain";
      }) isolated
      ++ map (
        name:
        let
          inherit ((guestConfig name).kp2pml30.vm) minMem startMem mem;
          onStep = mib: mib >= minMem && lib.mod (mib - minMem) 512 == 0;
        in
        {
          assertion = onStep startMem && onStep mem && startMem <= mem;
          message = "kp2pml30.vms.${name}: startMem and mem must lie on 512 MiB steps from minMem";
        }
      ) ballooned;

    # `vm-egress` holds the units' jumps, so a firewall reload keeps it
    networking.firewall.extraCommands = lib.mkIf (isolated != [ ]) (
      forFamilies (f: ''
        ${f.cmd} -w -N vm-egress 2>/dev/null || true
        ${f.cmd} -w -C OUTPUT -j vm-egress 2>/dev/null || ${f.cmd} -w -I OUTPUT -j vm-egress
      '')
      + lib.concatMapStrings egressRules isolated
    );

    services.openssh = {
      enable = true;
      # reached from the guest via the slirp gateway, i.e. over loopback
      settings.AllowUsers = builderUsers;
      authorizedKeysFiles = [ "/var/lib/vm-keys/%u/authorized_keys" ];
    };

    users.groups = {
      vm-builders = { };
      # may resize guests through /run/vm-ram
      vm-ram = { };
    }
    // lib.optionalAttrs (traversing != [ ]) { vm-homes.gid = data.gids.vm-homes; };
    users.users = perVm (
      name: v: _:
      lib.nameValuePair v.builderUser {
        isSystemUser = true;
        group = "vm-builders";
        extraGroups = lib.optional (lib.elem name traversing) "vm-homes";
        # sshd runs the forced `nix daemon --stdio` through it, so it needs a real shell
        shell = pkgs.bashInteractive;
        description = "Untrusted nix-daemon client for MicroVM ${name}";
      }
    );

    systemd.sockets = lib.listToAttrs (
      map (
        name:
        lib.nameValuePair "vm-ram-${name}" {
          description = "RAM control of MicroVM '${name}'";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "/run/vm-ram/${name}.sock" ];
          socketConfig = {
            SocketGroup = "vm-ram";
            SocketMode = "0660";
          };
        }
      ) ballooned
    );

    systemd.services =
      lib.listToAttrs (
        map (
          name:
          lib.nameValuePair "vm-ram-${name}" {
            description = "RAM control of MicroVM '${name}'";
            serviceConfig = {
              ExecStart = ramCommand "serve" name;
              # qemu's, which owns the QMP socket
              User = "microvm";
              Group = "kvm";
              CapabilityBoundingSet = [ "" ];
              LockPersonality = true;
              NoNewPrivileges = true;
              PrivateDevices = true;
              PrivateNetwork = true;
              PrivateTmp = true;
              ProtectControlGroups = true;
              ProtectHome = true;
              ProtectKernelModules = true;
              ProtectKernelTunables = true;
              ProtectSystem = "strict";
              ReadWritePaths = [ "${config.microvm.stateDir}/${name}" ];
              RestrictAddressFamilies = [ "AF_UNIX" ];
              RestrictNamespaces = true;
              SystemCallArchitectures = "native";
            };
          }
        ) ballooned
      )
      // lib.listToAttrs (
        map (
          name:
          let
            v = vmLib name;
            secret = "/run/secrets/headscale-preauth/${name}";
          in
          lib.nameValuePair "vm-tailnet-${name}" {
            description = "Tailnet pre-auth key for MicroVM '${name}'";
            # reruns on every VM start, since the guest deletes the key once enrolled; no Requires=, so
            # a change here never restarts the VM
            before = [ "microvm@${name}.service" ];
            wantedBy = [ "microvm@${name}.service" ];
            after = [ "decrypt-secrets.service" ];
            wants = [ "decrypt-secrets.service" ];
            serviceConfig.Type = "oneshot";
            script = ''
              set -euo pipefail
              install -d -m 0700 -o root -g root ${v.tailnetDir} ${v.tailnetState}
              if [ -s ${secret} ]; then
                install -m 0600 -o root -g root ${secret} ${v.tailnetKey}
              else
                rm -f ${v.tailnetKey}
              fi
            '';
          }
        ) tailnet
      )
      // lib.genAttrs (map (name: "microvm@${name}") (lib.unique (isolated ++ ballooned))) (
        unit:
        let
          name = lib.removePrefix "microvm@" unit;
          script = op: "+${pkgs.writeShellScript "vm-egress-${op}-${name}" (egressJump op name)}";
        in
        lib.mkMerge [
          (lib.mkIf (lib.elem name isolated) {
            after = [ "firewall.service" ];
            wants = [ "firewall.service" ];
            # the cgroup exists from the first Exec*; a missing chain keeps the VM down
            serviceConfig.ExecStartPre = [ (script "-A") ];
            serviceConfig.ExecStopPost = [ (script "-D") ];
          })
          (lib.mkIf (lib.elem name ballooned) {
            # `-`: a VM without its balloon beats no VM
            serviceConfig.ExecStartPost = [ "-${ramCommand "apply" name}" ];
          })
        ]
      )
      // perVm (
        name: v: _:
        lib.nameValuePair "vm-builder-key-${name}" {
          description = "Builder credentials for MicroVM '${name}'";
          before = [ "microvm@${name}.service" ];
          requiredBy = [ "microvm@${name}.service" ];
          # needs the host key that the guest is told to expect
          after = [ "sshd-keygen.service" ];
          wants = [ "sshd-keygen.service" ];
          wantedBy = [ "multi-user.target" ];
          path = with pkgs; [
            openssh
            coreutils
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            set -euo pipefail
            mkdir -p ${v.sshDir} ${builtins.dirOf v.authorizedKeysFile}

            if [ ! -e ${v.identityFile} ]; then
              ssh-keygen -t ed25519 -N "" -C ${v.builderUser} -f ${v.identityFile}
            fi

            # the account exists for exactly one operation
            printf 'command="%s daemon --stdio",restrict %s\n' \
              ${config.nix.package}/bin/nix "$(cat ${v.identityFile}.pub)" \
              > ${v.authorizedKeysFile}
            chmod 0644 ${v.authorizedKeysFile}

            printf '%s %s\n' ${v.hostAddress} "$(cat /etc/ssh/ssh_host_ed25519_key.pub)" \
              > ${v.knownHostsFile}
            chmod 0644 ${v.knownHostsFile}
          '';
        }
      );
  };
}
