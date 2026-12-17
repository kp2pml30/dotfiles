{
  config,
  pkgs,
  lib,
  ...
}:
let
  updateResolved = "${pkgs.update-systemd-resolved}/libexec/openvpn/update-systemd-resolved";
in
{
  options.kp2pml30.genlayer-vpn = lib.mkEnableOption "GenLayer's OpenVPN client, started by hand: `systemctl start openvpn-genlayer`";

  config = lib.mkIf config.kp2pml30.genlayer-vpn {
    services.openvpn.servers.genlayer = {
      autoStart = false;
      # The module's `updateResolvConf` bypasses systemd-resolved
      config = ''
        config /run/secrets/vpn/genlayer.ovpn
        # Only GenLayer's own routes go through the tunnel
        pull-filter ignore "redirect-gateway"
        # Larger packets get lost on the way, which hangs TLS handshakes
        mssfix 1400 fixed
        script-security 2
        up ${updateResolved}
        up-restart
        down ${updateResolved}
        down-pre
      '';
    };

    systemd.services.openvpn-genlayer = {
      after = [ "decrypt-secrets.service" ];
      requires = [ "decrypt-secrets.service" ];
    };
  };
}
