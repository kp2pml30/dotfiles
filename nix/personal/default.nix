{
  config,
  pkgs,
  inputs,
  lib,
  ...
}@args:
let
  cfg = config.kp2pml30;
  startsWith = prefix: str: builtins.substring 0 (builtins.stringLength prefix) str == prefix;
in
{
  options.kp2pml30 = {
    username = lib.mkOption {
      type = lib.types.str;
      default = "kp2pml30";
    };
    subUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "games" ];
      description = "Suffixes of `<username>-<suffix>` accounts the main user may sudo into without a password";
    };
    xserver = lib.mkEnableOption "";
    agent = {
      enable = lib.mkEnableOption "";
      local = lib.mkEnableOption "heavy weight local-only agent features (e.g. local models)";
      chatgpt = lib.mkEnableOption "ChatGPT desktop";
    };
    vscode = lib.mkEnableOption "";
    kitty = lib.mkEnableOption "";
    opera = lib.mkEnableOption "";
    gayming = {
      enable = lib.mkEnableOption "gaming setup (Steam, gamescope, game-wrapper)";
      width = lib.mkOption {
        type = lib.types.int;
        description = "gamescope output width used by game-wrapper";
      };
      height = lib.mkOption {
        type = lib.types.int;
        description = "gamescope output height used by game-wrapper";
      };
      refreshRate = lib.mkOption {
        type = lib.types.int;
        description = "gamescope output refresh rate (Hz) used by game-wrapper";
      };
      nvidiaOffloadDevice = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{4}");
        default = null;
        example = "10de:2d04";
        description = "Vulkan vendor:device of an NVIDIA GPU that game-wrapper renders on via PRIME render offload";
      };
      subUser = lib.mkEnableOption "the `<username>-games` sub-user";
    };
    guitar = lib.mkEnableOption "guitarix rig over pipewire's JACK";
    printing3d = lib.mkEnableOption "3D printing: CAD and slicer";
    messengers = {
      personal = lib.mkEnableOption "";
      work = lib.mkEnableOption "";
    };
  };

  imports = [
    ./graphical
    ./home.nix
    ./git.nix
    ./user.nix
    ./neovim.nix
    ./tui.nix
    ./agent
    ./wireless.nix
    ./audio.nix
    ./sync-files.nix
    ./ssh-hosts.nix
    ../xray.nix
  ];

  config = {

    kp2pml30.machine-kind = "personal";
    kp2pml30.oom-killer = true;

    boot.supportedFilesystems = [ "exfat" ] ++ lib.optional cfg.gayming.enable "ntfs";
    boot.loader.timeout = 30;

    documentation.doc.enable = false;

    services.logind.settings.Login = {
      HandlePowerKey = "poweroff";
      HandleLidSwitch = "hibernate";
    };

    # Lets tailscale route only the tailnet domain to MagicDNS instead of rewriting resolv.conf
    services.resolved.enable = true;

    services.pcscd = {
      enable = true;
    };

    programs.gnupg.agent = {
      enable = true;
      enableSSHSupport = true;
    };

    i18n.supportedLocales = [
      "C.UTF-8/UTF-8"
      "en_US.UTF-8/UTF-8"
      "ru_RU.UTF-8/UTF-8"
      "ja_JP.UTF-8/UTF-8"
    ];

    programs = {
      fish.enable = true;
    };

    environment.systemPackages = with pkgs; [
      fish
      fishPlugins.grc
      fishPlugins.bass
      nushell
      carapace

      python312 # needed for bass
      grc
    ];

    nixpkgs.config.allowUnfreePredicate =
      pkg:
      builtins.any (x: startsWith x (pkgs.lib.getName pkg)) [
        "vscode"
        "steam"
        "nvidia"
        "discord"
        "wechat"
      ]
      || builtins.elem (pkgs.lib.getName pkg) [
        "anytype-heart"
        "opera"
        "slack"
        "anytype"
        "claude-code"
        "chatgpt"
        "obsidian"
      ];
  };
}
