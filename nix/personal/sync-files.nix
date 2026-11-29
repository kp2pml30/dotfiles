{
  config,
  pkgs,
  lib,
  ...
}:
{
  config = lib.mkIf config.kp2pml30.sync-files.enable {
    kp2pml30.sync-files.user = config.kp2pml30.username;

    environment.systemPackages = with pkgs; [
      keepassxc
      kpcli
      keepmenu
      obsidian
      syncthingtray
    ];
  };
}
