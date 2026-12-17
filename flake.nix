{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    # canonical leaves so consumers below dedupe to a single node each
    systems.url = "github:nix-systems/default";
    flake-utils = {
      url = "github:numtide/flake-utils";
      inputs.systems.follows = "systems";
    };
    rust-overlay = {
      url = "github:oxalica/rust-overlay/stable";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    registry-crates-io = {
      url = "github:rust-lang/crates.io-index";
      flake = false;
    };
    nocargo = {
      url = "github:kp2pml30/nocargo/dev";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.git-hooks.follows = "git-hooks";
      inputs.registry-crates-io.follows = "registry-crates-io";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-generators = {
      url = "github:nix-community/nixos-generators";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    kp2pml30-moe = {
      url = "github:kp2pml30/kp2pml30.github.io";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
      inputs.systems.follows = "systems";
      inputs.git-hooks.follows = "git-hooks";
    };
    # Private repo, so hosts evaluating this input need a forgejo ssh key
    kp2pml30-moe-backend = {
      url = "git+ssh://forgejo@git.kp2pml30.moe/kp2pml30/website-backend.git";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.follows = "flake-utils";
      inputs.systems.follows = "systems";
      inputs.git-hooks.follows = "git-hooks";
      inputs.nocargo.follows = "nocargo";
      inputs.registry-crates-io.follows = "registry-crates-io";
    };

    code-flake = {
      url = "github:kp2pml30/code-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    claude-code = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.systems.follows = "systems";
    };

    herdr = {
      url = "github:ogulcancelik/herdr";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };

    agent-skills = {
      url = "github:Kyure-A/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # pinned to the installed `gh stack` extension version
    gh-stack = {
      url = "github:github/gh-stack/v0.1.1";
      flake = false;
    };

    zen-browser = {
      url = "github:youwen5/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    microvm = {
      url = "github:microvm-nix/microvm.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    simple-nixos-mailserver = {
      url = "gitlab:simple-nixos-mailserver/nixos-mailserver";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.git-hooks.follows = "git-hooks";
    };

    nora = {
      url = "github:getnora-io/nora/v1.4.4";
      flake = false;
    };

    # Image versions for nix/server/zulip.nix; main names the latest release
    docker-zulip = {
      url = "github:zulip/docker-zulip";
      flake = false;
    };
    docker-official-images = {
      url = "github:docker-library/official-images";
      flake = false;
    };

    # DDR v1.09 / BL31 v1.20, confirmed to train the 16GB LPDDR5 NanoPi M5; bump on purpose only
    rkbin = {
      url = "github:rockchip-linux/rkbin/74213af1e952c4683d2e35952507133b61394862";
      flake = false;
    };
    deficient = {
      url = "github:deficient/deficient";
      flake = false;
    };
    barbar-nvim = {
      url = "github:romgrk/barbar.nvim";
      flake = false;
    };
    feline-nvim = {
      url = "github:famiu/feline.nvim";
      flake = false;
    };
    vim-yadi = {
      url = "github:timakro/vim-yadi";
      flake = false;
    };
    nvim-web-devicons = {
      url = "github:nvim-tree/nvim-web-devicons";
      flake = false;
    };
    # Codex's model catalog; tracks main so `nix flake update` brings new models. On a hash mismatch, update it;
    # ya-coder's `codex_version` in dotfiles-private must satisfy its models' `minimal_client_version`
    codex-models = {
      url = "file+https://raw.githubusercontent.com/openai/codex/refs/heads/main/codex-rs/models-manager/models.json";
      flake = false;
    };

    # Private repo, so hosts evaluating this input need a forgejo ssh key
    ya-coder = {
      url = "git+ssh://forgejo@git.kp2pml30.moe/ya/coder.git?lfs=1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.systems.follows = "systems";
      inputs.rust-overlay.follows = "rust-overlay";
      inputs.git-hooks.follows = "git-hooks";
      inputs.microvm.follows = "microvm";
      inputs.nocargo.follows = "nocargo";
      inputs.registry-crates-io.follows = "registry-crates-io";
    };

    # Agent accounts and prompts; same forgejo ssh key requirement as ya-coder
    dotfiles-private = {
      url = "git+ssh://forgejo@git.kp2pml30.moe/kp2pml30/dotfiles-private.git";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.systems.follows = "systems";
      inputs.git-hooks.follows = "git-hooks";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      home-manager,
      nixos-generators,
      kp2pml30-moe,
      kp2pml30-moe-backend,
      code-flake,
      claude-code,
      ...
    }:
    let
      rootPath = self;
      data = import ./nix/data.nix {
        inherit lib;
        private = inputs.dotfiles-private;
      };
      linkTree = import ./nix/link-tree.nix lib;
      additionalArgs = {
        inherit
          inputs
          rootPath
          data
          linkTree
          ;
      };
      lib = nixpkgs.lib;
      forEachSystem = lib.genAttrs (import inputs.systems);

      nanopi-m5-modules = [
        {
          networking.hostName = "kp2pml30-nanopi-m5";
          networking.hostId = "0fe2738b";

          time.timeZone = "Asia/Tokyo";
        }

        ./nix/common.nix
        ./nix/server
        ./nix/headscale-client.nix

        {
          kp2pml30 = {
            short-hostname = "nanopi-m5";

            headscale-client.enable = true;
          };
        }
      ];
      # Executor guest for the ya-coder harness on nanopi-m5; see ./nix/coder-vm
      coder-vm =
        {
          name,
          system,
          hostId,
          cid,
          sshAddress,
          mem,
          startMem ? null,
          vcpu,
        }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [
            {
              networking.hostId = hostId;
              time.timeZone = "Asia/Tokyo";
            }

            inputs.microvm.nixosModules.microvm

            ./nix/common.nix

            ./nix/vm/guest.nix

            ./nix/coder-vm

            {
              kp2pml30 = {
                short-hostname = name;
                vm = {
                  inherit
                    name
                    cid
                    mem
                    startMem
                    vcpu
                    ;
                };
                coder-vm.sshAddress = sshAddress;
              };
            }
          ];
          specialArgs = additionalArgs // {
            inherit system;
          };
        };

      # nix/server submodules take these as module args even with all
      # services off.
      nanopi-m5-specialArgs = additionalArgs // {
        inherit
          self
          nixpkgs
          kp2pml30-moe
          kp2pml30-moe-backend
          ;
        system = "aarch64-linux";
      };
    in
    {
      nixosConfigurations = {
        vdsina = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";

          modules = [
            {
              networking.hostId = "e31a5cc1";
              time.timeZone = "Asia/Tokyo";

              kp2pml30.short-hostname = "vdsina";

              kp2pml30.server = {
                hostname = "kp2pml30.moe";
                nginx = true;
                forgejo-relay = true;
                hooks-relay = true;
                zulip-relay = true;
                nix-cache = true;
                xray = true;
                headscale = true;
                prometheus = true;
                mail-relay = true;
                canaries.plant = true;
                tunnel = "relay";
              };

              kp2pml30.headscale-client.enable = true;
            }

            ./nix/common.nix

            ./nix/server

            ./nix/headscale-client.nix

            ./nix/hardware/vdsina.nix

            nixos-generators.nixosModules.all-formats
          ];

          specialArgs = {
            inherit
              inputs
              kp2pml30-moe
              kp2pml30-moe-backend
              data
              ;
            system = "x86_64-linux";
          };
        };

        mini = nixpkgs.lib.nixosSystem rec {
          system = "x86_64-linux";
          modules = [
            ({ pkgs, ... }: {
              networking.hostName = "kp2pml30-personal-pc";
              networking.hostId = "e31a5cc2";

              time.timeZone = "Asia/Tokyo";

              nixpkgs.overlays = [
                claude-code.overlays.default
                code-flake.overlays.default
              ];

              boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

              # Root-equivalent: no boundary between these and the main user
              nix.settings.trusted-users = [
                "kp2pml30-work"
                "kp2pml30-work-personal"
              ];
            })

            ./nix/hardware/mini.nix

            ./nix/common.nix

            ./nix/personal

            ./nix/qemu.nix

            ./nix/vm

            ./nix/headscale-client.nix

            {
              kp2pml30 = {
                short-hostname = "mini";

                xserver = true;
                vscode = true;
                kitty = true;
                opera = true;
                gayming = {
                  enable = true;
                  width = 1920;
                  height = 1080;
                  refreshRate = 60;
                  nvidiaOffloadDevice = "10de:2d04";
                  subUser = true;
                };
                agent.enable = true;
                agent.local = true;
                sync-files.enable = true;
                nora-client.enable = true;

                qemu = true;

                vms.agent-vm = { };
                vms.coder-mini = {
                  autostart = true;
                  isolate = true;
                };

                xray-client = true;
                xray-client-id = "mini";

                genlayer-vpn = true;

                headscale-client.enable = true;

                boot.efiGrub = true;

                hardware.wireless = true;
                hardware.audio = true;

                guitar = true;
                printing3d = true;

                messengers.personal = true;
                messengers.work = true;

                # A new one needs its UID in dotfiles-private's data/uids.toml
                accounts.kp2pml30-work = {
                  agent = {
                    enable = true;
                    skipPermissions = true;
                  };
                  docker = true;
                };
                accounts.kp2pml30-work-personal = {
                  agent = {
                    enable = true;
                    skipPermissions = true;
                  };
                  docker = true;
                };
              };
            }
          ];
          specialArgs = additionalArgs // {
            inherit system;
          };
        };
        ideapad = nixpkgs.lib.nixosSystem rec {
          system = "x86_64-linux";
          modules = [
            {
              networking.hostName = "kp2pml30-personal-laptop";
              networking.hostId = "e31a5cc0";

              nixpkgs.overlays = [ code-flake.overlays.default ];
              time.timeZone = "Asia/Tokyo";
            }

            ./nix/hardware/ideapad.nix

            ./nix/common.nix

            ./nix/personal

            ./nix/headscale-client.nix

            {
              kp2pml30 = {
                short-hostname = "ideapad";

                xserver = true;
                vscode = true;
                kitty = true;
                opera = true;
                gayming = {
                  enable = true;
                  width = 1920;
                  height = 1080;
                  refreshRate = 60;
                };
                agent.enable = true;
                agent.chatgpt = true;
                sync-files.enable = true;

                boot.efiGrub = true;

                hardware.wireless = true;
                hardware.audio = true;

                messengers.personal = true;

                headscale-client.enable = true;
                messengers.work = true;
              };
            }
          ];
          specialArgs = additionalArgs // {
            inherit system;
          };
        };

        # Guest of `mini`: no store of its own, builds through the host daemon.
        # See ./nix/vm.
        agent-vm = nixpkgs.lib.nixosSystem rec {
          system = "x86_64-linux";
          modules = [
            {
              networking.hostId = "c1a0de00";
              time.timeZone = "Asia/Tokyo";

              nixpkgs.overlays = [
                claude-code.overlays.default
                code-flake.overlays.default
              ];
            }

            inputs.microvm.nixosModules.microvm

            ./nix/common.nix

            ./nix/vm/guest.nix

            ./nix/agent-vm

            ./nix/personal

            {
              kp2pml30 = {
                short-hostname = "agent-vm";

                username = "agent";

                vm = {
                  name = "agent-vm";
                  user = "agent";
                  cid = 42;
                  mem = 12288;
                  vcpu = 8;
                };

                agent.enable = true;
              };
            }
          ];
          specialArgs = additionalArgs // {
            inherit system;
          };
        };

        # Persistent agents; only nanopi-m5's harness reaches it, over loopback
        coder-nanopi = coder-vm {
          name = "coder-nanopi";
          system = "aarch64-linux";
          hostId = "c0de0001";
          cid = 43;
          sshAddress = "127.0.0.1";
          mem = 6144;
          vcpu = 6;
        };

        # Replicas; nanopi-m5's harness reaches it over the tailnet, which mini's firewall trusts
        coder-mini = coder-vm {
          name = "coder-mini";
          system = "x86_64-linux";
          hostId = "c0de0002";
          cid = 44;
          sshAddress = "0.0.0.0";
          mem = 16384;
          startMem = 8192;
          vcpu = 8;
        };

        # Deployed system: root on encrypted zfs on NVMe, unlocked over ssh (LAN
        # or tailnet) from the initrd. Flashing/rescue happens from nanopi-m5-sd below.
        nanopi-m5 = nixpkgs.lib.nixosSystem {
          modules = nanopi-m5-modules ++ [
            ./nix/hardware/nanopi-m5-homeserver/installed.nix

            inputs.simple-nixos-mailserver.nixosModules.default
            ./nix/server/mail/host.nix
            ./nix/server/mail/webmail.nix
            inputs.dotfiles-private.nixosModules.ya-coder

            ./nix/vm

            {
              kp2pml30.vms.coder-nanopi = {
                autostart = true;
                isolate = true;
              };

              kp2pml30.server = {
                tunnel = "host";
                forgejo = true;
                nora = true;
                embeddings = true;
                grafana = true;
                hooks = true;
                minecraft = true;
                zulip = true;
                canaries = {
                  plant = true;
                  honeypot = true;
                };
              };
              kp2pml30.nora-client.enable = true;
              kp2pml30.sync-files.enable = true;

              kp2pml30.zfs = {
                enable = true;
                unlock = "initrd-ssh";
                initrd-ssh.authorizedKeys = [
                  data.ssh-keys.kp2pml30-personal-pc
                  data.ssh-keys.kp2pml30-ideapad
                ];
                initrd-ssh.tailscale.enable = true;
              };
            }
          ];
          specialArgs = nanopi-m5-specialArgs;
        };

        # Bootable SD image, doubles as the installer for the config above.
        nanopi-m5-sd = nixpkgs.lib.nixosSystem {
          modules = nanopi-m5-modules ++ [
            ./nix/hardware/nanopi-m5-homeserver/sd-image.nix
          ];
          specialArgs = nanopi-m5-specialArgs;
        };
      };

      packages.aarch64-linux = {
        nanopi-m5-sd = self.nixosConfigurations.nanopi-m5-sd.config.system.build.sdImage;
        nanopi-m5-toplevel = self.nixosConfigurations.nanopi-m5.config.system.build.toplevel;
      };

      formatter = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          config = self.checks.${system}.pre-commit-check.config;
          inherit (config) package configFile;
          script = ''
            ${pkgs.lib.getExe package} run --all-files --config ${configFile}
          '';
        in
        pkgs.writeShellScriptBin "pre-commit-run" script
      );

      checks = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        {
          pre-commit-check = inputs.git-hooks.lib.${system}.run {
            src = ./.;
            excludes = [ "\.lock$" ];
            hooks = {
              check-commit-message = {
                enable = true;
                name = "check commit message";
                description = "Validate the commit message against conventional-commit rules.";
                entry = "${pkgs.python3}/bin/python3 ${./agents/skills/new-repo/example/support/scripts/check-commit-message.py} --message-file";
                language = "system";
                stages = [ "commit-msg" ];
              };

              trim-trailing-whitespace.enable = true;
              end-of-file-fixer.enable = true;
              detect-private-keys.enable = true;

              nixfmt.enable = true;
              ruff.enable = true;
              ruff-format.enable = true;
              taplo.enable = true;
              stylua.enable = true;
              editorconfig-checker = {
                enable = true;
                # formatters above own these
                excludes = [ "\\.(nix|pyi?|toml|lua)$" ];
              };
            };
          };
        }
      );

      devShells = forEachSystem (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          inherit (self.checks.${system}.pre-commit-check) shellHook enabledPackages;
        in
        {
          default = pkgs.mkShell {
            inherit shellHook;
            buildInputs = enabledPackages;
          };
        }
      );
    };
}
