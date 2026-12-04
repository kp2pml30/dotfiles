# Naming contract between the host module (./default.nix) and the guest module
# (./guest.nix). The work dir must resolve to the same absolute path on both
# sides: nix records indirect GC roots by the absolute path of the result
# symlink, and the host is the one who later resolves them. Links outside the
# share, e.g. in the guest's /tmp, root nothing on the host.
name: rec {
  workDir = "/vms/${name}";
  homeDir = "${workDir}/home";
  # stands in for /var/tmp, which lives in the guest's RAM like /tmp
  varTmpDir = "${workDir}/var-tmp";

  sshDir = "${workDir}/ssh";
  identityFile = "${sshDir}/id_ed25519";

  # the host drops the guest's headscale pre-auth key here; tailscaled keeps its node identity beside it
  tailnetDir = "${workDir}/tailnet";
  tailnetKey = "${tailnetDir}/preauth";
  tailnetState = "${tailnetDir}/state";
  knownHostsFile = "${sshDir}/known_hosts";

  # slirp gateway; qemu routes it to the host's loopback
  hostAddress = "10.0.2.2";

  builderUser = "vm-${name}";
  authorizedKeysFile = "/var/lib/vm-keys/${builderUser}/authorized_keys";
}
