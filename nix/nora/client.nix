{
  config,
  options,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.kp2pml30.nora-client;
  toml = pkgs.formats.toml { };
  host = lib.head (lib.splitString ":" (lib.removePrefix "http://" cfg.url));

  # Configs here are linked only while nora is up; tools skip the dangling links otherwise
  runDir = "/run/nora-client";
  configs = {
    "cargo-config.toml" = toml.generate "cargo-config.toml" {
      source = {
        crates-io.replace-with = "nora";
        nora.registry = "sparse+${cfg.url}/cargo/index/";
      };
    };
    "pip.conf" = pkgs.writeText "pip.conf" ''
      [global]
      index-url = ${cfg.url}/simple/
      # pip ignores plain-http indexes otherwise
      trusted-host = ${host}
    '';
  };
  forConfigs = f: lib.concatMapStrings f (lib.attrNames configs);
in
{
  options.kp2pml30.nora-client = {
    enable = lib.mkEnableOption "fetching packages through nora with cargo, go, pip and pnpm";
    url = lib.mkOption {
      type = lib.types.str;
      default = (import ./common.nix).url;
    };
    cargoUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.optional (options ? home-manager) config.kp2pml30.username;
      description = "Users whose ~/.cargo/config.toml points at nora; needs home-manager";
    };
  };

  config = lib.mkIf cfg.enable (
    {
      # Only tools that keep the registry URL out of lockfiles (not npm, bun, uv, poetry),
      # configured system-wide so projects and users still override it
      environment.sessionVariables.pnpm_config_registry = "${cfg.url}/npm/";
      environment.etc."pip.conf".source = "${runDir}/pip.conf";
      # `|` falls back on any error, so go keeps working while nora is down
      environment.sessionVariables.GOPROXY = "${cfg.url}/go|https://proxy.golang.org|direct";

      systemd.services.nora-client-probe = {
        description = "Point package managers at nora while it is reachable";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
          "headscale-enroll.service"
          "nora.service"
        ];
        path = [ pkgs.curl ];
        serviceConfig = {
          Type = "oneshot";
          RuntimeDirectory = "nora-client";
          RuntimeDirectoryPreserve = true;
        };
        script = ''
          if curl -fsS -o /dev/null --max-time 5 --retry 5 --retry-delay 2 --retry-all-errors ${cfg.url}/ready; then
            echo "nora is up"
            ${forConfigs (name: ''
              ln -sfn ${configs.${name}} ${runDir}/.${name}.tmp
              mv -T ${runDir}/.${name}.tmp ${runDir}/${name}
            '')}
          else
            echo "nora is down, falling back to default registries"
            rm -f ${forConfigs (name: "${runDir}/${name} ")}
          fi
        '';
      };
      systemd.timers.nora-client-probe = {
        wantedBy = [ "timers.target" ];
        # Tailnet DNS may not be up for the boot-time run; wall-clock also re-probes right after resume
        timerConfig = {
          OnBootSec = "1min";
          OnCalendar = "*:0/15";
        };
      };
    }
    # Cargo has neither a system config nor env vars for [source], so it is per user
    // lib.optionalAttrs (options ? home-manager) {
      home-manager.users = lib.genAttrs cfg.cargoUsers (
        _:
        { config, ... }:
        {
          home.file.".cargo/config.toml".source =
            config.lib.file.mkOutOfStoreSymlink "${runDir}/cargo-config.toml";
        }
      );
    }
  );
}
