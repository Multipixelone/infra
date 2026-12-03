{
  flake.modules.nixos.pc = {
    boot.supportedFilesystems = [ "nfs" ];
    fileSystems."/media/alexandria" = {
      device = "192.168.6.9:/volume1/homes/tunnel";
      options = [
        "nfsvers=4.1"
        "x-systemd.automount"
        "noauto"
      ];

      fsType = "nfs";

    };
    fileSystems."/media/media" = {
      device = "192.168.6.9:/volume1/Media";
      options = [
        "nfsvers=4.1"
        "x-systemd.automount"
        "noauto"
      ];

      fsType = "nfs";

    };
  };
}
