{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30;
in
{
  home-manager.users = lib.mapAttrs (_: _: {
    programs.git = {
      enable = true;
      lfs.enable = true;
      settings = {
        user.name = cfg.username;
        user.email = "kp2pml30@gmail.com";
        init.defaultBranch = "main";

        push = {
          autoSetupRemote = true;
          default = "simple";
        };
        pull.rebase = true;
        fetch.prune = true;
        rebase = {
          autoStash = true;
          autoSquash = true;
        };
        branch.sort = "-committerdate";
        # replay conflict resolutions when the same branch is rebased again
        rerere.enabled = true;
        protocol.http.allow = "never";
        # Anonymous HTTPS only: one that needs auth fails instead of prompting (with GIT_TERMINAL_PROMPT below)
        core.askPass = "${pkgs.coreutils}/bin/false";
      };
    };
  }) (lib.filterAttrs (_: account: account.git) cfg.accounts);

  environment.sessionVariables.GIT_TERMINAL_PROMPT = "0";
}
