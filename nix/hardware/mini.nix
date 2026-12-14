{
  pkgs,
  inputs,
  lib,
  config,
  data,
  ...
}:
let
  games = config.users.users."${config.kp2pml30.username}-games";
in
{
  imports = [
    ./common.nix
    ./nvidia.nix
  ];

  # `/` and friends come from kp2pml30.zfs.datasets; pool flags as in the nanopi README
  kp2pml30.zfs.enable = true;

  # ESP is 512M and every generation costs a kernel + a zfs initrd on it
  boot.loader.grub.configurationLimit = 5;

  # Pre-zfs system on nvme0n1p5, kernel and initrd copied to the ESP by hand.
  # Drop together with p5.
  boot.loader.grub.extraEntries = ''
    menuentry "NixOS on ext4 (pre-zfs)" {
      search --no-floppy --fs-uuid --set=root B19C-E7B1
      linux /ext4-fallback/bzImage init=/nix/store/z2m809brrvampz5zf5ayah8iqwl4awcf-nixos-system-kp2pml30-personal-pc-27.05.20261209.a349d4b/init pcie_aspm=off root=fstab loglevel=4 lsm=landlock,yama,bpf
      initrd /ext4-fallback/initrd
    }
  '';

  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/B19C-E7B1";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  fileSystems."/mnt/g" = {
    device = "/dev/disk/by-uuid/A5B55E09BE187005";
    # "ntfs" is a read-only legacy alias in kernels >= 6.12
    fsType = "ntfs3";
    options = [
      "users"
      "exec"
      "nofail"
      # wine checks prefix owner UID, ntfs has no on-disk owner -> map to the user
      "uid=${toString games.uid}"
      "gid=${toString config.ids.gids.users}"
      "umask=022"
    ];
  };

  fileSystems."/mnt/d" = {
    device = "/dev/disk/by-uuid/C1E9-8BA0";
    fsType = "exfat";
    options = [
      "users"
      "exec"
      "nofail"
      "uid=${toString games.uid}"
      "gid=${toString config.ids.gids.users}"
      "umask=022"
    ];
  };

  fileSystems."/mnt/g/SteamLibrary/steamapps/compatdata" = {
    device = "${games.home}/.local/share/Steam/steamapps/compatdata-g";
    fsType = "none";
    options = [
      "bind"
      "nofail"
    ];
  };

  fileSystems."/mnt/d/SteamLibrary/steamapps/compatdata" = {
    device = "${games.home}/.local/share/Steam/steamapps/compatdata-d";
    fsType = "none";
    options = [
      "bind"
      "nofail"
    ];
  };

  swapDevices = [ { device = "/dev/disk/by-partuuid/e4f655fd-3320-450b-966b-083452efbfdc"; } ];

  boot.kernelPackages = pkgs.linuxPackages_latest;
  boot.kernelParams = [ "pcie_aspm=off" ];
  boot.kernelModules = [ "kvm-amd" ];
  # AX210 firmware 89 hangs TX queues ("Queue N is stuck") under the default power-save scheme
  boot.extraModprobeConfig = ''
    options iwlmvm power_scheme=1
  '';

  # the RTL9210B bridge behind /mnt/g stops answering after an idle period and
  # then fails to re-enumerate: keep it and its 0bda:0432 hub out of runtime
  # suspend and USB3 U1/U2
  services.udev.extraRules =
    let
      noLpm = pkgs.writeShellScript "usb-no-u1u2" ''
        dev=''${DEVPATH##*/}
        case "$dev" in
          *.*) iface=''${dev%.*}:1.0 port=''${dev%.*}-port''${dev##*.} ;;
          *) iface=''${dev%%-*}-0:1.0 port=usb''${dev%%-*}-port''${dev##*-} ;;
        esac
        echo 0 > "/sys/bus/usb/devices/$iface/$port/usb3_lpm_permit"
      '';
    in
    ''
      ACTION=="add", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="0bda", ATTR{idProduct}=="9210|0432", ATTR{power/control}="on", RUN+="${noLpm}"
    '';

  environment.systemPackages = with pkgs; [
    exfat
    gptfdisk
    parted
    pciutils
  ];

  hardware.cpu.amd.updateMicrocode = true;

  services.openssh = {
    enable = true;
    ports = [ 22 ];
    openFirewall = false; # reachable only via tailnet (trusted interface)
    settings.AllowUsers = [ "kp2pml30" ];
  };

  users.users.kp2pml30.openssh.authorizedKeys.keys = [
    data.ssh-keys.kp2pml30-ideapad
  ];

  programs.nix-ld.enable = true;

  systemd.tmpfiles.rules = [
    "L+ /lib/ld-musl-x86_64.so.1 - - - - ${pkgs.musl}/lib/ld-musl-x86_64.so.1"
  ];

  home-manager.users.${config.kp2pml30.username}.programs.git.settings = {
    user.signingkey = "0x1739F9D8BA250D04!";
    commit.gpgsign = true;
    tag.gpgSign = true;
  };

  hardware = {
    graphics = {
      enable = true;
      enable32Bit = true;
      extraPackages = with pkgs; [
      ];

      extraPackages32 = with pkgs; [
      ];
    };

    nvidia.prime = {
      reverseSync.enable = true;
      nvidiaBusId = "PCI:5:0:0";
      amdgpuBusId = "PCI:198:0:0";
    };
  };

  networking = {
    useDHCP = lib.mkDefault true;
    extraHosts = lib.concatMapStringsSep "\n" (domain: "0.0.0.0 ${domain}") [
      "overseauspider.yuanshen.com"
      "log-upload-os.hoyoverse.com"
      "log-upload-os.mihoyo.com"
      "dump.gamesafe.qq.com"

      "apm-log-upload-os.hoyoverse.com"
      "zzz-log-upload-os.hoyoverse.com"

      "log-upload.mihoyo.com"
      "devlog-upload.mihoyo.com"
      "uspider.yuanshen.com"
      "sg-public-data-api.hoyoverse.com"
      "hkrpg-log-upload-os.hoyoverse.com"
      "public-data-api.mihoyo.com"

      "prd-lender.cdp.internal.unity3d.com"
      "thind-prd-knob.data.ie.unity3d.com"
      "thind-gke-usc.prd.data.corp.unity3d.com"
      "cdp.cloud.unity3d.com"
      "remote-config-proxy-prd.uca.cloud.unity3d.com"

      "pc.crashsight.wetest.net"
    ];
  };

  virtualisation.docker.enable = true;
}
