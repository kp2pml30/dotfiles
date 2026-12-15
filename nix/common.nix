{
  pkgs,
  lib,
  config,
  data,
  ...
}:
let
  groupByAttr =
    attr:
    lib.foldlAttrs (
      acc: _: v:
      acc // { ${v.${attr}} = (acc.${v.${attr}} or [ ]) ++ [ v.fqdn ]; }
    ) { } data.network.addresses;
  groupToLines = lib.mapAttrsToList (ip: domains: "${ip} ${lib.concatStringsSep " " domains}");
in
{
  imports = [
    ./secrets
    ./sync-files
    ./oom-killer.nix
    ./zfs.nix
    ./nora/client.nix
  ];

  options.swapDevices = lib.mkOption {
    type = lib.types.listOf (
      lib.types.submodule {
        config = lib.mkIf config.kp2pml30.hardware.encrypted-swap {
          discardPolicy = lib.mkDefault "both";
          randomEncryption = {
            enable = lib.mkDefault true;
            allowDiscards = lib.mkDefault true;
          };
        };
      }
    );
  };

  options.kp2pml30 = {
    short-hostname = lib.mkOption {
      type = lib.types.str;
      description = "Short identifier for this host (e.g. mini, vdsina). Used as the default for tailscale id, encrypted-secret recipient id, etc.";
    };

    # Broad host profile. Declared here (not in ./personal) so hardware modules
    # shared with headless hosts can gate graphical/home-manager extras on it.
    # The ./personal profile sets this to "personal"; everything else is a
    # server.
    machine-kind = lib.mkOption {
      type = lib.types.enum [
        "server"
        "personal"
      ];
      #default = "server";
      description = "Host profile; gates graphical/home-manager-only config in shared modules.";
    };

    hardware = {
      wireless = lib.mkEnableOption "";
      audio = lib.mkEnableOption "";
      encrypted-swap = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Encrypt swap devices with a fresh random key every boot. Rules out hibernation; devices must be addressed by PARTUUID.";
      };
    };
  };

  config = {
    networking.extraHosts = lib.concatStringsSep "\n" (
      groupToLines (groupByAttr "ipv4") ++ groupToLines (groupByAttr "ipv6")
    );
    system.stateVersion = "24.05";

    users.mutableUsers = false;

    services.openssh.settings = {
      PasswordAuthentication = lib.mkDefault false;
      KbdInteractiveAuthentication = lib.mkDefault false;
      PermitRootLogin = lib.mkDefault "no";

      # PQ-hybrid KEX only. Both algorithms mix in X25519 so the connection
      # is at least as strong as classical ECDH even if the PQ part breaks.
      # Requires OpenSSH >= 9.9 on the client (mlkem768) or >= 9.0 (sntrup761).
      KexAlgorithms = [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512@openssh.com"
      ];
    };

    console.keyMap = "us";

    systemd.tmpfiles.rules = [
      "L+ /bin/rm - - - - ${pkgs.coreutils}/bin/rm"
    ];

    nix.gc = {
      automatic = true;
      dates = "weekly";
      # Without it every generation stays rooted and gc frees next to nothing
      options = "--delete-older-than 30d";
    };

    boot = {
      tmp.useTmpfs = true;
    };

    systemd.services.nix-daemon = {
      environment.TMPDIR = "/var/tmp";
    };

    networking.firewall.enable = true;

    nix.settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      extra-substituters = [
        "https://nix-community.cachix.org"
        "https://cache.nix.kp2pml30.moe"
      ]
      # needs credentials, which only personal machines carry
      ++ lib.optional (config.kp2pml30.machine-kind == "personal") "https://nix-cache.ygr.ai/genlayer";
      extra-trusted-public-keys = [
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        "genlayer:hMvP8BkI2v8E3BtzMB9HQyIEZz/ahNdBZo/JEQ5hpVA="
        "cache.nix.kp2pml30.moe:9izVvysdKza7+bjw2gI/etkDVfEQy+kne2aU/TZpA5o="
      ];
      auto-optimise-store = true;
      sandbox = true;
      sandbox-fallback = false;
      fallback = true;
      download-attempts = 10;
      connect-timeout = 15;
      stalled-download-timeout = 60;
      # allow members of wheel to push store paths via SSH for
      # `nixos-rebuild --target-host`; root is implicitly trusted.
      trusted-users = [
        "root"
        "@wheel"
      ];
    };
    environment.systemPackages = with pkgs; [
      curl
      (writers.writePython3Bin "kp2-download" { doCheck = false; } (builtins.readFile ./download.py))
      (writeShellApplication {
        name = "nvim-secret";
        runtimeInputs = [
          coreutils
          neovim
        ];
        text = ''
          runtime_dir="$(mktemp -d /dev/shm/nvim-secret.XXXXXX)"
          cleanup() {
            rm -rf "$runtime_dir"
          }
          trap cleanup EXIT HUP INT TERM

          export TMPDIR="$runtime_dir/tmp"
          export XDG_CACHE_HOME="$runtime_dir/cache"
          export XDG_STATE_HOME="$runtime_dir/state"
          mkdir -p "$TMPDIR" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"

          nvim \
            -n \
            -i NONE \
            -u NONE \
            -U NONE \
            --cmd 'set noswapfile nobackup nowritebackup noundofile noshelltemp secure nomodeline modelines=0 viminfo= shada= history=0 directory=/dev/shm// backupdir=/dev/shm// undodir=/dev/shm// viewdir=/dev/shm//' \
            "$@"
        '';
      })
      neovim
      bash
      git
      kitty.terminfo

      zip
      unzip
      xz
      zstd
      gnutar

      diffutils
      file
      tree
      gnused
      gnugrep
      stow
      xxd
      b3sum

      killall
      gnupg
      age
    ];

    programs = {
      neovim.enable = true;
      neovim.defaultEditor = true;

      git = {
        enable = true;
        lfs.enable = true;
        config = {
          init.defaultBranch = "main";
          core.excludesFile = pkgs.writeText "gitignore-global" ''
            .local
            [._]*.sw[a-p]
            [._]sw[a-p]
          '';
        };
      };
    };
  };
}
