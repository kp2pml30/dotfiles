{
  config,
  options,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.kp2pml30.vm;
  vm = import ./lib.nix cfg.name;
  nixRemote = "mounted-ssh-ng://${vm.builderUser}@${vm.hostAddress}";

  # deterministic locally-administered address, so the guest keeps its lease
  mac =
    let
      h = builtins.hashString "sha256" cfg.name;
      byte = i: builtins.substring (2 * i) 2 h;
    in
    "02:00:00:${byte 0}:${byte 1}:${byte 2}";
in
{
  options.kp2pml30.vm = {
    name = lib.mkOption {
      type = lib.types.str;
      description = "MicroVM name; must match this nixosConfigurations attribute and the host's kp2pml30.vms entry.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      description = "Guest user that owns the work dir and drives nix through the host daemon.";
    };
    cid = lib.mkOption {
      type = lib.types.ints.positive;
      description = "vsock context id, unique per host, >= 3. Used for ssh from the host (`microvm -s <name>`).";
    };
    mem = lib.mkOption {
      type = lib.types.ints.positive;
      default = 8192;
      description = "RAM in MiB.";
    };
    vcpu = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4;
      description = "Virtual cores.";
    };
    builderGroup = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Group whose members also build through the host. The key then stays root-owned: ssh accepts a group-readable key only from a reader that does not own it.";
    };
  };

  config = lib.mkMerge [
    (lib.optionalAttrs (options ? home-manager) {
      # a guest-side collect would run against the read-only store
      home-manager.users.${cfg.user}.nix.gc.automatic = lib.mkForce false;
    })
    {
      networking = {
        hostName = cfg.name;
        useDHCP = lib.mkForce false;
        useNetworkd = true;
      };
      systemd.network.networks."10-eth" = {
        matchConfig.Type = "ether";
        networkConfig.DHCP = "yes";
      };

      microvm = {
        hypervisor = "qemu";
        inherit (cfg) mem vcpu;

        shares = [
          # The host owns the store; the guest never writes one. No writable
          # overlay on purpose: it would give the guest a second, diverging db.
          # `cache = "auto"` keeps virtiofsd's 1s dentry timeouts, so a path the
          # host just built can read as missing for up to a second; "never" trades
          # that away for a lookup round trip on every store access.
          {
            tag = "ro-store";
            source = "/nix/store";
            mountPoint = "/nix/store";
            proto = "virtiofs";
            readOnly = true;
          }
          {
            tag = "vm-work";
            source = vm.workDir;
            mountPoint = vm.workDir;
            proto = "virtiofs";
          }
        ];

        interfaces = [
          {
            type = "user";
            id = "vm-${cfg.name}";
            inherit mac;
          }
        ];

        vsock = {
          cid = cfg.cid;
          ssh.enable = true;
        };
      };

      # Everything outside the work dir is tmpfs and dies with the VM, so the
      # user's home lives in the share; home-manager follows users.users.<u>.home.
      users.users.${cfg.user}.home = vm.homeDir;
      systemd.tmpfiles.rules = [
        "d ${vm.homeDir} 0700 ${cfg.user} users -"
        "d ${vm.varTmpDir} 1777 root root -"
        (
          if cfg.builderGroup == null then
            "z ${vm.identityFile} 0600 ${cfg.user} users -"
          else
            "z ${vm.identityFile} 0640 root ${cfg.builderGroup} -"
        )
      ]
      # per-user dirs keep their names; ya-coder's executor excludes its own
      ++ lib.optionals (!(config.services.ya-coder-executor.enable or false)) [
        "x /tmp/ya-*"
        "x ${vm.varTmpDir}/ya-*"
      ];

      # The private /tmp/ya-<uid in base32hex> ya-coder's executor gives workload users, with
      # `var` linking its disk-backed twin; left on /tmp when someone else holds a name
      environment.extraInit = ''
        if [ "$UID" -ne 0 ]; then
          _digits=0123456789abcdefghijklmnopqrstuv _n=$UID _name=
          while _name=''${_digits:_n%32:1}$_name; _n=$((_n / 32)); [ "$_n" -ne 0 ]; do :; done
          _private() { mkdir -m 0700 "$1" 2>/dev/null || { [ -d "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && chmod 0700 "$1"; }; }
          if _private "/tmp/ya-$_name"; then
            export TMPDIR="/tmp/ya-$_name" TMP="/tmp/ya-$_name"
            _private "${vm.varTmpDir}/ya-$_name" && ln -sfn "${vm.varTmpDir}/ya-$_name" "$TMPDIR/var"
          fi
          unset -f _private
          unset _digits _n _name
        fi
      '';

      programs.ssh.extraConfig = ''
        Host ${vm.hostAddress}
          User ${vm.builderUser}
          IdentityFile ${vm.identityFile}
          IdentitiesOnly yes
          UserKnownHostsFile ${vm.knownHostsFile}
      '';

      nix = {
        settings.extra-experimental-features = [ "mounted-ssh-store" ];

        # The host is the only store owner; a guest daemon would be a second
        # writer against the same /nix/store.
        gc.automatic = lib.mkForce false;
        optimise.automatic = lib.mkForce false;
      };
      systemd.services.nix-daemon.enable = false;
      systemd.sockets.nix-daemon.enable = false;

      # Deliberately pam_env rather than nix.conf or environment.variables:
      # boot-time nix (microvm's registerClosure, home-manager activation, which
      # runs a login shell) must keep using the local db, while every login
      # session goes to the host.
      environment.sessionVariables.NIX_REMOTE = nixRemote;
      # user managers, such as a lingering agent's, run no boot-time nix
      systemd.user.settings.Manager.DefaultEnvironment = "NIX_REMOTE=${nixRemote}";
      security.sudo.extraConfig = ''
        Defaults env_keep += "NIX_REMOTE"
      '';

      # `nixos-rebuild` here would write to a read-only store.
      system.switch.enable = lib.mkForce false;
    }
  ];
}
