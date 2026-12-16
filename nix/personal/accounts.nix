{
  config,
  lib,
  utils,
  pkgs,
  data,
  ...
}:
let
  cfg = config.kp2pml30;
  subAccounts = lib.removeAttrs cfg.accounts [ cfg.username ];
  having = feature: lib.filterAttrs (_: account: account.${feature}) cfg.accounts;
  runtimeDir = name: "/run/user/${toString config.users.users.${name}.uid}";

  rootless = config.virtualisation.docker.rootless;
  rootlessConfig = (pkgs.formats.json { }).generate "daemon.json" rootless.daemon.settings;

  account =
    { config, ... }:
    {
      options = {
        home = lib.mkOption {
          type = lib.types.bool;
          default = config.agent.enable || config.docker;
          defaultText = lib.literalExpression "agent.enable || docker";
          description = "Home-manager with the shell setup; the other toggles need it";
        };
        git = lib.mkOption {
          type = lib.types.bool;
          default = config.home;
          defaultText = lib.literalExpression "home";
          description = "Git config, without commit signing";
        };
        neovim = lib.mkOption {
          type = lib.types.bool;
          default = config.home;
          defaultText = lib.literalExpression "home";
          description = "Neovim with plugins";
        };
        herdr = lib.mkOption {
          type = lib.types.bool;
          default = config.home;
          defaultText = lib.literalExpression "home";
          description = "Herdr, on hosts with kitty";
        };
        agent = {
          enable = lib.mkEnableOption "Claude prompts, skills and scratch dir, on hosts with `kp2pml30.agent.enable`";
          skipPermissions = lib.mkEnableOption "dropping the prompts Claude keeps even in bypass permissions mode";
        };
        docker = lib.mkEnableOption "a rootless docker daemon of the account's own";
        linger = lib.mkOption {
          type = lib.types.bool;
          default = config.docker;
          defaultText = lib.literalExpression "docker";
          description = "Run user services from boot; only for sub-accounts, which sudo gives no login session";
        };
      };
    };
in
{
  options.kp2pml30.accounts = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule account);
    default = { };
    example = lib.literalExpression ''{ "kp2pml30-work" = { agent.enable = true; docker = true; }; }'';
    description = ''
      Accounts by full name. All but the main one are created here, with the UID from `data.uids`,
      and the main user may sudo into them without a password.
    '';
  };

  config = {
    kp2pml30.accounts.${cfg.username} = {
      home = true;
      agent.enable = cfg.agent.enable;
    };

    assertions = lib.mapAttrsToList (name: a: {
      assertion = a.home || !(a.git || a.neovim || a.herdr || a.agent.enable || a.docker);
      message = "kp2pml30.accounts.${name}: its features need `home`";
    }) cfg.accounts;

    security.sudo.extraRules = lib.optional (subAccounts != { }) {
      users = [ cfg.username ];
      runAs = lib.concatStringsSep "," (lib.attrNames subAccounts);
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    };

    users.users = lib.mapAttrs (name: a: {
      isNormalUser = true;
      uid = data.uids.${name};
      shell = pkgs.fish;
      # an explicit false, as null would leave it on after the toggle is dropped
      linger = lib.mkDefault a.linger;
    }) subAccounts;

    # A lingering user manager must start with the files home-manager links
    systemd.services = lib.mapAttrs' (
      name: _:
      lib.nameValuePair "home-manager-${utils.escapeSystemdPath name}" {
        before = [ "user@${toString config.users.users.${name}.uid}.service" ];
      }
    ) (lib.filterAttrs (_: a: a.linger && a.home) subAccounts);

    # sudo opens no logind session, so nothing else sets these
    home-manager.users = lib.mkMerge [
      (lib.mapAttrs (name: _: {
        home.sessionVariables = {
          XDG_RUNTIME_DIR = runtimeDir name;
          DBUS_SESSION_BUS_ADDRESS = "unix:path=${runtimeDir name}/bus";
        };
      }) (lib.filterAttrs (_: a: a.linger && a.home) subAccounts))
      (lib.mapAttrs (name: _: {
        home.sessionVariables.DOCKER_HOST = "unix://${runtimeDir name}/docker.sock";
      }) (having "docker"))
    ];

    virtualisation.docker.rootless.enable = having "docker" != { };
    systemd.user.services.docker = lib.mkIf (having "docker" != { }) {
      # `|`: any of them
      unitConfig.ConditionUser = lib.mkForce (map (name: "|${name}") (lib.attrNames (having "docker")));
      # The 2nd socket is in the daemon's private /run: containers that bind-mount /var/run/docker.sock get this daemon
      serviceConfig.ExecStart = lib.mkForce "${rootless.package}/bin/dockerd-rootless --config-file=${rootlessConfig} -H unix://%t/docker.sock -H unix:///run/docker.sock";
    };
  };
}
