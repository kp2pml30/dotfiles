{
  config,
  lib,
  pkgs,
  inputs,
  data,
  ...
}:
let
  cfg = config.kp2pml30.coder-vm;
  vm = import ../vm/lib.nix config.kp2pml30.vm.name;
  ya = inputs.ya-coder.packages.${pkgs.stdenv.hostPlatform.system}.default;

  executor = "ai-executor";
  agents = "ai-agents";
  workers = map (i: "ai-${toString i}") (lib.range 1 cfg.workers);
in
{
  options.kp2pml30.coder-vm = {
    workers = lib.mkOption {
      type = lib.types.ints.between 1 8;
      default = 8;
      description = "Workload users `ai-1`..`ai-N`, 1 per concurrently attached agent; data/uids.toml defines 8.";
    };
    users = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = workers;
      description = "Workload users, for the harness's `[executor.*].users`.";
    };
    sshAddress = lib.mkOption {
      type = lib.types.str;
      description = "Host IPv4 address that forwards to the guest's sshd.";
    };
    sshPort = lib.mkOption {
      type = lib.types.port;
      default = 2222;
      description = "Host port that forwards to the guest's sshd.";
    };
  };

  config = {
    kp2pml30.machine-kind = "server";

    kp2pml30.vm = {
      user = executor;
      builderGroup = agents;
    };

    users.groups = {
      ${executor}.gid = data.gids.${executor};
      ${agents}.gid = data.gids.${agents};
    };

    users.users = {
      # administration: `ssh root@vsock/<cid>` from the host, or the forwarded port
      root.openssh.authorizedKeys.keys = [ data.ssh-keys.kp2pml30-personal-pc ];
      ${executor} = {
        isNormalUser = true;
        uid = data.uids.${executor};
        group = executor;
        extraGroups = [ agents ];
        openssh.authorizedKeys.keys = [ data.ssh-keys.ya-coder-executor ];
      };
    }
    // lib.genAttrs workers (name: {
      isNormalUser = true;
      uid = data.uids.${name};
      group = agents;
      # agents keep their private dirs under ~/.local/share/ya/coder, so homes live in the share
      home = "${vm.workDir}/users/${name}";
    });

    security.sudo.extraRules = [
      {
        users = [ executor ];
        runAs = lib.concatStringsSep "," workers;
        commands = [
          {
            command = "ALL";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];

    # The share mounts after activation, so `createHome` would land on the tmpfs below it.
    # `coder` is the daemon root, the harness's `[executor.*].root`; workload users traverse it
    systemd.tmpfiles.rules = [
      "d ${vm.workDir}/coder 0755 ${executor} ${executor} -"
      "d ${vm.workDir}/users 0755 root root -"
      "d ${vm.workDir}/sshd 0700 root root -"
    ]
    ++ map (name: "d ${vm.workDir}/users/${name} 0700 ${name} ${agents} -") workers;

    services.openssh = {
      enable = true;
      settings = {
        AllowUsers = [
          executor
          "root"
        ];
        PermitRootLogin = "prohibit-password";
      };
      # outside the share the host key would change every boot
      hostKeys = [
        {
          type = "ed25519";
          path = "${vm.workDir}/sshd/ssh_host_ed25519_key";
        }
      ];
    };
    networking.firewall.allowedTCPPorts = [ 22 ];

    microvm.forwardPorts = [
      {
        from = "host";
        host.address = cfg.sshAddress;
        host.port = cfg.sshPort;
        guest.port = 22;
      }
    ];

    environment.systemPackages = with pkgs; [
      ya
      curl
      diffutils
      fd
      file
      gawk
      git
      gnumake
      gnused
      jq
      patch
      ripgrep
      unzip
      which
    ];
  };
}
