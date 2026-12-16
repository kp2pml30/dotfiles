{
  pkgs,
  lib,
  inputs,
  rootPath,
  config,
  ...
}:
let
  cfg = config.kp2pml30;
  fromInput =
    name: attrs:
    pkgs.vimUtils.buildVimPlugin (
      {
        pname = name;
        version = inputs.${name}.shortRev;
        src = inputs.${name};
      }
      // attrs
    );
  nvimConfig = builtins.readFile (rootPath + "/home/.config/nvim/init.lua");
in
{
  home-manager.users = lib.mapAttrs (_: _: {
    programs.neovim = {
      enable = true;
      defaultEditor = true;

      withRuby = true;
      withPython3 = true;

      extraPackages = with pkgs; [
        fzf
        ripgrep
        fd
      ];

      plugins = with pkgs.vimPlugins; [
        nvim-treesitter.withAllGrammars
        nvim-autopairs
        which-key-nvim
        fzf-lua
        (pkgs.vimUtils.buildVimPlugin {
          pname = "review";
          version = "0";
          src = rootPath + "/home/.config/nvim/review.nvim";
        })
        nvim-lspconfig
        nvim-tree-lua
        tokyonight-nvim
        (fromInput "barbar-nvim" { doCheck = false; })
        (fromInput "feline-nvim" { doCheck = false; })
        (fromInput "vim-yadi" { })
        (fromInput "nvim-web-devicons" { })
      ];

      initLua = nvimConfig;
    };
  }) (lib.filterAttrs (_: account: account.neovim) cfg.accounts);
}
