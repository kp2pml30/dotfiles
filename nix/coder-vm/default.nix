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
  executorCfg = config.services.ya-coder-executor;
  vm = import ../vm/lib.nix config.kp2pml30.vm.name;

  executor = "ai-executor";
  agents = "ai-agents";
  workers = map (i: "ai-${toString i}") (lib.range 1 cfg.workers);
  containers = "/var/lib/containers-rootless";
in
{
  imports = [
    inputs.ya-coder.nixosModules.executor
    # pins persistent agents to their own workload users
    inputs.dotfiles-private.nixosModules.ya-coder-executor
    ../headscale-client.nix
  ];

  options.kp2pml30.coder-vm = {
    workers = lib.mkOption {
      type = lib.types.ints.between 1 8;
      default = 8;
      description = "Pool workload users `ai-1`..`ai-N`, 1 per concurrently attached agent; dotfiles-private data/uids.toml defines 8.";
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
      # the host's vm-homes: its nix-daemon client checks GC roots in workload homes
      vm-host-nix.gid = data.gids.vm-homes;
    };

    # agents fetch nothing to resolve flake names; the system registry pins nixpkgs
    nix.settings.flake-registry = "";

    # The harness reads root and knowledge from here
    services.ya-coder-executor = {
      enable = true;
      user = executor;
      root = "${vm.workDir}/coder";
      # workload users must traverse the view parent; the default is in ai-executor's private home
      knowledge = "${vm.workDir}/coder/knowledge";
      unixUsers = workers;
      # per worker: 1 runaway must not take the guest down, yet big builds still fit
      poolMemoryMax = config.kp2pml30.vm.mem * 1024 * 1024 * 3 / 4;
      poolPidsMax = 4096;
      workloadGroup = agents;
      # agents keep their private dirs under ~/.local/share/ya/coder, so homes live in the share
      homes = "${vm.workDir}/users";
      homesGroup = "vm-host-nix";
      varTmpRoot = vm.varTmpDir;
      # builds go through the VM host's nix-daemon
      passEnv = [ "NIX_REMOTE" ];
      environment.NIX_REMOTE = config.environment.sessionVariables.NIX_REMOTE;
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
    // lib.genAttrs (executorCfg.unixUsers ++ lib.attrValues executorCfg.pinnedUnixUsers) (name: {
      uid = data.uids.${name};
    });

    # The share mounts after activation, so `createHome` would land on the tmpfs below it
    systemd.tmpfiles.rules = [ "d ${vm.workDir}/sshd 0700 root root -" ];

    services.openssh = {
      enable = true;
      settings = {
        AllowUsers = [
          executor
          "root"
        ];
        PermitRootLogin = "prohibit-password";
        # a session whose client vanished would keep the harness's git forward port taken
        ClientAliveInterval = 15;
        ClientAliveCountMax = 3;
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

    # tag:ai comes with the key; executor VMs reach each other and nothing else
    kp2pml30.headscale-client = {
      enable = true;
      preauthFile = vm.tailnetKey;
    };
    # a reusable key left on the share would let a guest root mint tag:ai nodes; the host recopies it each start
    systemd.services.headscale-enroll.postStart = "rm -f ${vm.tailnetKey}";
    # outside the share the node identity would change every boot
    fileSystems."/var/lib/tailscale" = {
      device = vm.tailnetState;
      fsType = "none";
      options = [
        "bind"
        "x-systemd.requires-mounts-for=${vm.workDir}"
      ];
    };

    microvm.forwardPorts = [
      {
        from = "host";
        host.address = cfg.sshAddress;
        host.port = cfg.sshPort;
        guest.port = 22;
      }
    ];

    # Rootless podman for persistent agents, whose subordinate ids executor.nix sets. Their
    # graphroots get a disk of their own: overlay can't stack on virtiofs, and /tmp is RAM
    microvm.volumes = [
      {
        image = "containers.img";
        label = "containers";
        mountPoint = containers;
        size = 32 * 1024;
      }
    ];
    systemd.tmpfiles.settings.containers-rootless = lib.mapAttrs' (
      _: user:
      lib.nameValuePair "${containers}/${toString config.users.users.${user}.uid}" {
        d = {
          mode = "0700";
          inherit user;
          group = agents;
        };
      }
    ) executorCfg.pinnedUnixUsers;
    virtualisation.podman.enable = true;
    virtualisation.containers = {
      # pool workers have no dir here, so they pass their own `--root`
      storage.settings.storage.rootless_storage_path = "${containers}/$UID";
      # registry images and the agents' own; nothing from other transports
      policy = {
        default = [ { type = "reject"; } ];
        transports =
          let
            accept = [ { type = "insecureAcceptAnything"; } ];
          in
          {
            docker = lib.genAttrs [ "docker.io" "ghcr.io" "quay.io" ] (_: accept);
          }
          // lib.genAttrs [ "containers-storage" "oci" "oci-archive" "docker-archive" "dir" ] (_: {
            "" = accept;
          });
      };
    };

    # Checkouts get LFS files through the harness's git relay
    programs.git = {
      enable = true;
      lfs.enable = true;
      # Pointer files instead of a failed checkout
      config.lfs.skipdownloaderrors = true;
    };
    environment.systemPackages = with pkgs; [
      curl
      diffutils
      fd
      file
      gawk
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
