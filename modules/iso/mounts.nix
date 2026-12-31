{
  flake.modules.nixos.recoveryMounts =
    { lib, ... }:
    let
      # Read only the declarations, not evaluated hosts or their private inputs.
      args = {
        inherit lib;
        config = { };
        pkgs = { };
      };
      hardware =
        host:
        let
          module = (import ../${host}/hardware-configuration.nix args).configurations.nixos.${host}.module;
          declarations = if builtins.isFunction module then module args else module;
        in
        declarations.fileSystems;

      # Impa declares a layout, not filesystem UUIDs. Do not publish its disk ID.
      disko = (import ../impa/disko.nix args).configurations.nixos.impa.module;
      layout = lib.evalModules {
        modules = [
          disko
          { options.disko.devices = lib.mkOption { type = lib.types.raw; }; }
        ];
      };
      only =
        values:
        assert builtins.length values == 1;
        builtins.head values;
      partitions = layout.config.disko.devices.disk.impa.content.partitions;
      impa = {
        ${partitions.ESP.content.mountpoint}.fsType = partitions.ESP.content.format;
      }
      // lib.mapAttrs' (
        name: volume:
        lib.nameValuePair volume.mountpoint {
          fsType = partitions.root.content.type;
          options = [ "subvol=${name}" ];
        }
      ) partitions.root.content.subvolumes;

      hint =
        _: fs:
        let
          selectors = builtins.filter (lib.hasPrefix "subvol=") (fs.options or [ ]);
          subvol = lib.removePrefix "subvol=" (only selectors);
        in
        {
          inherit (fs) fsType;
        }
        // lib.optionalAttrs (fs ? device) { inherit (fs) device; }
        // lib.optionalAttrs (fs.fsType == "btrfs") {
          subvol =
            assert builtins.match "/?@[a-zA-Z0-9_-]*" subvol != null;
            subvol;
        };
      hints = builtins.mapAttrs (
        _: filesystems:
        builtins.mapAttrs hint (
          builtins.intersectAttrs {
            "/" = null;
            "/boot" = null;
            "/boot/efi" = null;
            "/home" = null;
            "/nix" = null;
          } filesystems
        )
      ) ((lib.genAttrs [ "link" "iot" "marin" "zelda" ] hardware) // { inherit impa; });

      rootMount =
        host:
        let
          root = hints.${host}."/";
          uuid = "[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}";
          replayGuard = {
            ext4 = "noload";
            btrfs = "rescue=nologreplay,subvol=${root.subvol}";
          };
        in
        assert builtins.match "/dev/disk/by-uuid/${uuid}" root.device != null;
        {
          what = root.device;
          where = "/mnt/recovery/${host}";
          type = root.fsType;
          options = "ro,nosuid,nodev,noexec,${replayGuard.${root.fsType}}";
          wantedBy = [ ];
          unitConfig.DefaultDependencies = false;
          before = [ "umount.target" ];
          conflicts = [ "umount.target" ];
        };
    in
    {
      environment.etc."recovery/filesystems.json".text =
        let
          json = builtins.toJSON hints;
        in
        assert !builtins.hasContext json && !lib.hasInfix "/nix/store/" json;
        json;
      systemd.mounts = map rootMount [
        "iot"
        "marin"
        "zelda"
      ];
    };
}
