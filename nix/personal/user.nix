{
  pkgs,
  config,
  lib,
  inputs,
  data,
  ...
}:
let
  cfg = config.kp2pml30;
  subUsers = map (s: "${cfg.username}-${s}") cfg.subUsers;
in
{
  nix.settings.trusted-users = [ cfg.username ];

  security.sudo.extraRules = lib.optional (subUsers != [ ]) {
    users = [ cfg.username ];
    runAs = lib.concatStringsSep "," subUsers;
    commands = [
      {
        command = "ALL";
        options = [ "NOPASSWD" ];
      }
    ];
  };

  users.users =
    lib.genAttrs subUsers (name: {
      isNormalUser = true;
      uid = data.uids.${name};
      shell = pkgs.fish;
    })
    // {
      ${cfg.username} = {
        isNormalUser = true;
        uid = data.uids.kp2pml30;
        extraGroups = [
          "wheel" # sudo
          "networkmanager"
          "dialout"
          "uucp" # esp32
          "docker"
          "cdrom"
        ];
        shell = pkgs.fish;
        hashedPassword = "$6$UK6oHr2gPRYD4Rak$lgF.mYReC0jahNuI4kt0j/CsrajVzMprvp3HgjKwwsjYHU6/Ur9jfROXZbKhhpyCLRmnlCpWeRCbHEYO/jhIv/";
      };
    };
}
