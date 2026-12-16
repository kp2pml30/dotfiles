{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.kp2pml30;
  user = "${cfg.username}-games";
  uid = toString config.users.users.${user}.uid;
  # Under /run, not the main user's 0700 runtime dir, so the games user can reach it alone
  pulseDir = "/run/${user}-pulse";

  # Steam's controller rules grant the active seat via uaccess, which the games user never is
  controllerRules = pkgs.runCommand "steam-input-group-udev-rules" { } ''
    mkdir -p $out/lib/udev/rules.d
    rules=$out/lib/udev/rules.d/70-steam-input-group.rules
    grep -h 'TAG+="uaccess"' ${pkgs.steam-devices-udev-rules}/lib/udev/rules.d/*.rules \
      | grep -v 'RUN' \
      | sed -e 's/TAG+="uaccess"/GROUP="steam-input"/' -e '/MODE=/!s/$/, MODE="0660"/' \
      > $rules
    cat >> $rules <<'EOF'
    SUBSYSTEM=="input", ENV{ID_INPUT_JOYSTICK}=="1", ENV{ID_INPUT_KEYBOARD}!="1", ENV{ID_INPUT_MOUSE}!="1", GROUP="steam-input", MODE="0660"
    # uinput is writable by the games user: X must not take keys or pointer motion from any virtual device
    SUBSYSTEM=="input", DEVPATH=="/devices/virtual/input/*", ENV{ID_INPUT}="", ENV{LIBINPUT_IGNORE_DEVICE}="1"
    EOF
  '';

  # A pulse server of its own: the main one lets any client load modules, which run as the main user
  pulseConf = pkgs.writeText "pipewire-pulse-games.conf" (
    builtins.toJSON {
      "context.spa-libs" = {
        "audio.convert.*" = "audioconvert/libspa-audioconvert";
        "support.*" = "support/libspa-support";
      };
      "context.modules" = [
        { name = "libpipewire-module-protocol-native"; }
        { name = "libpipewire-module-client-node"; }
        { name = "libpipewire-module-adapter"; }
        { name = "libpipewire-module-metadata"; }
        { name = "libpipewire-module-protocol-pulse"; }
      ];
      "pulse.properties" = {
        "server.address" = [ "unix:${pulseDir}/native" ];
        "server.dbus-name" = "";
        "pulse.allow-module-loading" = false;
      };
    }
  );

  # Host clipboard and primary selection stay out of the nested display, in both directions
  gamescope = pkgs.gamescope.overrideAttrs (old: {
    patches = old.patches ++ [ ./gamescope-no-host-clipboard.patch ];
  });

  # The command talks only to gamescope's private Xwayland, never to the main user's display
  games-run = pkgs.writeShellApplication {
    name = "games-run";
    runtimeInputs = [
      gamescope
      pkgs.xhost
    ];
    text = ''
      if [ $# -eq 0 ]; then
        echo "usage: games-run <command> [args...]" >&2
        exit 2
      fi
      if [ "''${GAMES_RUN_INNER:-}" != 1 ]; then
        exec env GAMES_RUN_INNER=1 gamescope \
          -W ${toString cfg.gayming.width} -H ${toString cfg.gayming.height} \
          -r ${toString cfg.gayming.refreshRate} \
          ${
            lib.optionalString (
              cfg.gayming.nvidiaOffloadDevice != null
            ) "--prefer-vk-device ${cfg.gayming.nvidiaOffloadDevice}"
          } \
          -- "$0" "$@"
      fi
      xhost +SI:localuser:${user}
      # The cwd is likely the main user's 0700 home, where Steam's bubblewrap would fail to chdir
      cd /
      exec ${config.security.wrapperDir}/sudo -u ${user} -- ${pkgs.coreutils}/bin/env -u XAUTHORITY -u WAYLAND_DISPLAY \
        DISPLAY="$DISPLAY" \
        PATH=${config.security.wrapperDir}:/etc/profiles/per-user/${user}/bin:/run/current-system/sw/bin \
        XDG_RUNTIME_DIR=/run/user/${uid} \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${uid}/bus \
        PULSE_SERVER=unix:${pulseDir}/native \
        SDL_AUDIODRIVER=pulseaudio \
        SDL_AUDIO_DRIVER=pulseaudio \
        "$@"
    '';
  };

  steam-isolated = pkgs.writeShellScriptBin "steam-isolated" ''
    exec ${lib.getExe games-run} ${lib.getExe config.programs.steam.package} "$@"
  '';

  # Same-named user entries shadow the system ones in rofi and for steam:// links
  shadowEntry = pkg: file: from: to: {
    "applications/${file}".source = pkgs.runCommand file { } ''
      sed 's|^Exec=${from} |Exec=${to} |' ${pkg}/share/applications/${file} > $out
    '';
  };
in
lib.mkIf (cfg.gayming.enable && cfg.gayming.subUser) {
  kp2pml30.accounts.${user} = { };

  users.users.${user} = {
    linger = true;
    extraGroups = [ "steam-input" ];
  };

  services.udev.packages = [ controllerRules ];

  systemd.tmpfiles.rules = [
    "d ${pulseDir} 0700 ${cfg.username} ${config.users.users.${cfg.username}.group} -"
    # Explicit mask: on reruns `d` zeroes it and `a+` would not recalculate it
    "a+ ${pulseDir} - - - - u:${user}:--x,m::--x"
  ];

  # Still a full pulse client of the main user's audio: microphone and other apps' output included
  systemd.user.services.pipewire-pulse-games = {
    description = "PipeWire PulseAudio server for ${user}";
    unitConfig.ConditionUser = cfg.username;
    after = [ "pipewire.service" ];
    bindsTo = [ "pipewire.service" ];
    wantedBy = [ "default.target" ];
    serviceConfig = {
      ExecStart = "${config.services.pipewire.package}/bin/pipewire-pulse -c ${pulseConf}";
      Restart = "on-failure";
      Slice = "session.slice";
    };
  };

  environment.systemPackages = [
    games-run
    steam-isolated
  ];

  home-manager.users.${cfg.username}.xdg.dataFile =
    shadowEntry config.programs.steam.package "steam.desktop" "steam" "${lib.getExe steam-isolated}"
    //
      shadowEntry pkgs.prismlauncher "org.prismlauncher.PrismLauncher.desktop" "prismlauncher"
        "${lib.getExe games-run} prismlauncher";
}
