{ config, lib, ... }:
let
  iso = config.flake.nixosConfigurations.iso.config;
  inventory = builtins.fromJSON iso.environment.etc."recovery/filesystems.json".text;
  rootUUID = host: lib.removePrefix "/dev/disk/by-uuid/" inventory.${host}."/".device;
in
{
  # Opt in explicitly: this boots the release ISO, not a NixOS test node.
  perSystem =
    { pkgs, system, ... }:
    {
      legacyPackages = lib.optionalAttrs (system == "x86_64-linux") {
        recovery-vm =
          pkgs.runCommand "recovery-vm"
            {
              nativeBuildInputs = with pkgs; [
                btrfs-progs
                e2fsprogs
                python3
                qemu_test
              ];
              meta.timeout = 1500;
            }
            ''
              mkdir -p ext4 btrfs/@
              echo iot-sentinel > ext4/sentinel
              echo marin-sentinel > btrfs/@/sentinel
              truncate -s 64M iot.raw
              truncate -s 256M marin.raw
              mkfs.ext4 -F -U ${lib.escapeShellArg (rootUUID "iot")} -d ext4 iot.raw
              mkfs.btrfs -f -U ${lib.escapeShellArg (rootUUID "marin")} --rootdir btrfs --subvol rw:@ marin.raw
              sha256sum iot.raw marin.raw > before

              timeout -k 10s 22m python3 -u ${./_vm/boot.py} \
                ${iso.system.build.isoImage}/${iso.image.filePath} ${./_vm/guest.sh} \
                ${lib.escapeShellArg config.flake.meta.owner.username} \
                ${lib.escapeShellArg (rootUUID "iot")} ${lib.escapeShellArg (rootUUID "marin")}

              sha256sum -c before
              echo 'Recovery ISO powered off; both fixture hashes unchanged.' > "$out"
            '';
      };
    };
}
