{
  pkgs,
  lib,
  config,
  inputs,
  rootPath,
  ...
}:
let
  cfg = config.kp2pml30;

  keyOverrides = rootPath + "/home/.zen/custom-keys-overrides.json";

  # customKeys.json is about:keyboard's store, rewritten by zen on every UI edit, so
  # overrides are merged in on activation; `{}` clears a key. A running zen keeps its
  # in-memory copy and drops the merge on its next save, so restart zen after a switch
  mergeCustomKeys = pkgs.writeShellScript "zen-merge-custom-keys" ''
    set -eu
    dir="$HOME/.zen/default"
    file="$dir/customKeys.json"
    mkdir -p "$dir"
    [ -s "$file" ] || echo '{}' > "$file"
    trap 'rm -f "$file.tmp"' EXIT
    ${pkgs.jq}/bin/jq -c --slurpfile ov ${keyOverrides} '. + $ov[0]' "$file" > "$file.tmp"
    mv "$file.tmp" "$file"
  '';
in
lib.mkIf cfg.xserver {
  environment.systemPackages = [
    inputs.zen-browser.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  home-manager.users.${cfg.username} =
    { lib, ... }:
    {
      # zen creates profiles on first run; pin one so user.js has a home
      home.file.".zen/profiles.ini" = {
        source = rootPath + "/home/.zen/profiles.ini";
      };

      home.file.".zen/default/user.js" = {
        source = rootPath + "/home/.zen/default/user.js";
      };

      home.file.".zen/default/chrome/userChrome.css" = {
        source = rootPath + "/home/.zen/default/chrome/userChrome.css";
      };

      home.sessionVariables.BROWSER = "zen";

      xdg.mimeApps.defaultApplications = builtins.listToAttrs (
        map
          (t: {
            name = t;
            value = [ "zen.desktop" ];
          })
          [
            "x-scheme-handler/http"
            "x-scheme-handler/https"
            "x-scheme-handler/about"
            "x-scheme-handler/unknown"
            "application/xhtml+xml"
          ]
      );

      home.activation.zenCustomKeys = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${mergeCustomKeys}
      '';
    };
}
