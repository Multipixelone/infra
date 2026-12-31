{
  configurations.nixos.iso.module =
    { pkgs, ... }:
    {
      # The minimal installer already includes parted, gptfdisk, testdisk and ddrescue.
      environment.systemPackages = with pkgs; [
        # partitioning and disk recovery
        tparted
        safecopy
        fsarchiver
        partclone
        ddrutility
        sleuthkit

        # filesystem recovery
        dislocker
        ext4magic
        myrescue
        extundelete
        xfs-undelete
        fatcat
        chntpw
      ];
    };
}
