{
  pkgs,
  modulesPath,
  inputs,
  ...
}:
let
  uboot = pkgs.callPackage ./uboot.nix { rkbinSrc = inputs.rkbin; };
in
{
  imports = [
    "${modulesPath}/installer/sd-card/sd-image-aarch64.nix"
    ./default.nix
  ];

  # Without gpu.nix's pinned rail, panfrost probe can hang the SoC
  boot.blacklistedKernelModules = [ "panfrost" ];

  sdImage.firmwarePartitionOffset = 16;

  sdImage.postBuildCommands = ''
    dd if=${uboot}/u-boot-rockchip.bin \
      of=$img \
      bs=512 seek=64 \
      conv=notrunc,fsync
  '';

  # This image doubles as the installer for the root-on-zfs system (see README).
  boot.supportedFilesystems.zfs = true;
  boot.zfs.forceImportRoot = false;
  environment.systemPackages = with pkgs; [
    zfs
    parted
    gptfdisk
    e2fsprogs
  ];
}
