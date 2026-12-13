{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.kp2pml30;
  # guitarix is a JACK client; pw-jack points it at pipewire's jack implementation, so no
  # separate jack2 daemon
  guitarix = pkgs.symlinkJoin {
    name = "guitarix-pw-jack";
    paths = [ pkgs.guitarix ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      rm $out/bin/guitarix
      makeWrapper ${lib.getExe' pkgs.pipewire.jack "pw-jack"} $out/bin/guitarix \
        --add-flags ${lib.getExe pkgs.guitarix}
    '';
  };
in
lib.mkIf cfg.guitar {
  # Amp simulation is monitored live, so the round trip has to stay inaudible.
  services.pipewire.extraConfig.pipewire."92-low-latency"."context.properties" = {
    "default.clock.rate" = 48000;
    "default.clock.quantum" = 256;
    "default.clock.min-quantum" = 64;
    "default.clock.max-quantum" = 512;
  };

  users.users.${cfg.username}.packages = [
    guitarix
    pkgs.qpwgraph
  ];
}
