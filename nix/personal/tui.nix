{
  config,
  pkgs,
  inputs,
  lib,
  ...
}@args:
let
  cfg = config.kp2pml30;
in
{
  config = {
    nixpkgs.overlays = lib.optionals cfg.agent.enable [
      inputs.claude-code.overlays.default
    ];
    programs = {
      tmux.enable = true;
      htop.enable = true;
    };

    environment.systemPackages = with pkgs; [
      # libgit2-sys 0.16 needs libgit2 1.7, nixpkgs has a newer one
      (joshuto.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ pkg-config ];
        buildInputs = old.buildInputs ++ [ zlib ];
        # cargoSetupHook exports LIBGIT2_NO_VENDOR=1 before this
        preBuild = (old.preBuild or "") + ''
          export LIBGIT2_NO_VENDOR=0
        '';
      }))
      ncdu
      timewarrior
      p7zip
      lazydocker
      gh
    ];

    home-manager.users.${cfg.username}.xdg.desktopEntries = lib.mkIf cfg.xserver {
      htop = {
        name = "htop";
        comment = "Process monitor";
        exec = "kitty -e htop";
        terminal = false;
        categories = [
          "Utility"
          "System"
          "Monitor"
          "X-TUI"
        ];
      };
      ncdu = {
        name = "ncdu";
        comment = "Disk usage analyzer";
        exec = "kitty -e ncdu";
        terminal = false;
        categories = [
          "Utility"
          "System"
          "X-TUI"
        ];
      };
      lazydocker = {
        name = "lazydocker";
        comment = "Docker TUI";
        exec = "kitty -e lazydocker";
        terminal = false;
        categories = [
          "Utility"
          "Development"
          "X-TUI"
        ];
      };
    };
  };
}
