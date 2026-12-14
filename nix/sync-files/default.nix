{
  config,
  pkgs,
  lib,
  data,
  ...
}:
let
  syncCfg = config.kp2pml30.sync-files;
  host = config.kp2pml30.short-hostname;
  user = syncCfg.user;
  home = "/home/${user}";
  syncDir = "${home}/sync";
  uid = toString config.users.users.${user}.uid;
  gid = toString config.users.groups.users.gid;
  tailscaleEnabled = config.services.tailscale.enable;
  tailscaleInterface = config.services.tailscale.interfaceName;
  # A committed cert pins this host's device ID; its key comes from nix/secrets
  pinnedCert = ./. + "/${host}.cert.pem";
  pinned = builtins.pathExists pinnedCert;
  nixDevices = lib.mapAttrs (name: id: {
    inherit id;
    addresses = [ "tcp://${name}.ts.kp2pml30.moe:22000" ];
  }) (removeAttrs (import ./devices.nix) [ host ]);
  offNixDevices = lib.mapAttrs (_: dev: {
    id = dev.syncthing;
    addresses = [ "dynamic" ];
  }) (import ./off-nix-devices.nix);
  allDevices = nixDevices // offNixDevices;
  deviceNames = builtins.attrNames allDevices;
  mountNotes = builtins.elem host (
    lib.splitString "\n" (lib.fileContents (data.secrets + "/data/fs/notes.recipients"))
  );
  stignore = pkgs.writeText "sync-stignore" ''
    /notes/decrypted/
    /notes/decrypted/**
    .stfolder/
  '';
in
{
  options.kp2pml30.sync-files = {
    enable = lib.mkEnableOption "personal notes and password sync";
    user = lib.mkOption {
      type = lib.types.str;
      default = "kp2pml30";
    };
  };

  config = lib.mkIf syncCfg.enable {
    services.tailscale.enable = lib.mkDefault true;

    environment.systemPackages = [ pkgs.syncthing ] ++ lib.optional mountNotes pkgs.gocryptfs;

    programs.fuse.userAllowOther = lib.mkIf mountNotes true;

    systemd.tmpfiles.rules = [
      "d ${syncDir} 0700 ${user} users - -"
      "d ${syncDir}/notes 0700 ${user} users - -"
      "d ${syncDir}/notes/encrypted 0700 ${user} users - -"
      "d ${syncDir}/notes/decrypted 0700 ${user} users - -"
      "d ${syncDir}/notes/public 0700 ${user} users - -"
      "C ${syncDir}/.stignore 0600 ${user} users - ${stignore}"
    ];

    services.syncthing = {
      enable = true;
      user = user;
      group = "users";
      dataDir = syncDir;
      configDir = "${home}/.config/syncthing";
      cert = lib.mkIf pinned "${pinnedCert}";
      key = lib.mkIf pinned "/run/secrets/syncthing/${host}.key";
      openDefaultPorts = false;
      overrideDevices = true;
      overrideFolders = true;
      settings = {
        devices = allDevices;
        folders.sync = {
          label = "sync";
          path = syncDir;
          devices = deviceNames;
          type = "sendreceive";
          ignorePerms = true;
          versioning = {
            type = "staggered";
            params = {
              cleanInterval = "3600";
              maxAge = "31536000";
            };
          };
        };
        options = {
          globalAnnounceEnabled = false;
          relaysEnabled = false;
          natEnabled = false;
          urAccepted = -1;
        };
        gui = {
          address = "127.0.0.1:8384";
          # Keeps prometheus scraping should the GUI ever get a password
          metricsWithoutAuth = true;
        };
      };
    };

    networking.firewall.interfaces = lib.mkIf tailscaleEnabled {
      ${tailscaleInterface} = {
        allowedTCPPorts = [ 22000 ];
        allowedUDPPorts = [
          22000
          21027
        ];
      };
    };

    systemd.services.syncthing = {
      after =
        lib.optional tailscaleEnabled "tailscaled.service" ++ lib.optional pinned "decrypt-secrets.service";
      wants = lib.optional tailscaleEnabled "tailscaled.service";
      requires = lib.optional pinned "decrypt-secrets.service";
    };

    # Mounts once the vault first arrives via syncthing, not only at boot
    systemd.paths.gocryptfs-notes = lib.mkIf mountNotes {
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathExists = "${syncDir}/notes/encrypted/gocryptfs.conf";
    };

    systemd.services.gocryptfs-notes = lib.mkIf mountNotes {
      description = "Mount encrypted Obsidian notes";
      wantedBy = [ "multi-user.target" ];
      after = [ "decrypt-secrets.service" ];
      requires = [ "decrypt-secrets.service" ];
      unitConfig.ConditionPathExists = [
        "/run/secrets/fs/notes"
        "${syncDir}/notes/encrypted/gocryptfs.conf"
      ];
      path = [
        pkgs.coreutils
        pkgs.fuse3
        pkgs.gocryptfs
        pkgs.util-linux
      ];
      serviceConfig = {
        Type = "simple";
        User = "root";
        Restart = "on-failure";
        RestartSec = "15s";
        ExecStartPre = [
          "${pkgs.coreutils}/bin/install -d -m 0700 -o ${user} -g users ${syncDir}/notes/encrypted"
          "${pkgs.coreutils}/bin/install -d -m 0700 -o ${user} -g users ${syncDir}/notes/decrypted"
        ];
        ExecStart = "${pkgs.gocryptfs}/bin/gocryptfs -fg -allow_other -force_owner ${uid}:${gid} -nosyslog -passfile /run/secrets/fs/notes ${syncDir}/notes/encrypted ${syncDir}/notes/decrypted";
        ExecStop = "${pkgs.util-linux}/bin/umount ${syncDir}/notes/decrypted";
      };
    };
  };
}
