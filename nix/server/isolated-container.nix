{
  lib,
  iface,
  # Off for Docker's bridges, which Docker masquerades itself
  nat ? true,
  # TCP ports of the host it may connect to
  hostPorts ? [ ],
}:
let
  # Internet only: not the host, the LAN, Docker's bridges or the tailnet via the host
  privateRanges = [
    "10.0.0.0/8"
    "100.64.0.0/10"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
  ];
  # mangle runs before Docker's filter chains, which would accept its bridges
  rules =
    map (net: {
      cmd = "iptables";
      # With br_netfilter, a bridge's own traffic passes here too
      rule = "FORWARD -i ${iface} ! -o ${iface} -d ${net} -j DROP";
    }) privateRanges
    ++ [
      {
        cmd = "ip6tables";
        rule = "FORWARD -i ${iface} -j DROP";
      }
      {
        cmd = "ip46tables";
        rule = "INPUT -i ${iface} -m conntrack ! --ctstate ESTABLISHED,RELATED -j DROP";
      }
    ]
    # Each is inserted at the top, so these end up before the drop
    ++ map (port: {
      cmd = "iptables";
      rule = "INPUT -i ${iface} -p tcp --dport ${toString port} -j ACCEPT";
    }) hostPorts;
in
{
  networking.nat = lib.mkIf nat {
    enable = true;
    internalInterfaces = [ iface ];
  };
  networking.firewall.extraCommands = lib.concatMapStrings (r: ''
    ${r.cmd} -t mangle -I ${r.rule}
  '') rules;
  networking.firewall.extraStopCommands = lib.concatMapStrings (r: ''
    ${r.cmd} -t mangle -D ${r.rule} 2>/dev/null || true
  '') rules;
}
