# Standalone Disko module constructor, not a live host import. The caller must
# verify the by-id link resolves to the intended blank whole OS disk. Pure Nix
# cannot inspect the disk, detect other installations or verify capacity.
{
  lib,
  host,
  device,
  confirm,
  espSize,
  swapSize ? null,
}:
let
  validSize = size: builtins.isString size && builtins.match "[1-9][0-9]*[MG]" size != null;
  needsSwap = builtins.elem host [
    "marin"
    "zelda"
  ];
  isLink = host == "link";

  # Evaluate Impa's existing module in isolation. Supply the required device
  # explicitly, never relying on the live module's install default.
  impa = lib.evalModules {
    modules = [
      (import ../modules/impa/disko.nix { inherit lib; }).configurations.nixos.impa.module
      {
        options.disko.devices = lib.mkOption { type = lib.types.raw; };
        config.impa.install.diskDevice = device;
      }
    ];
  };

  espOptions = {
    iot = [
      "fmask=0077"
      "dmask=0077"
    ];
    marin = [
      "fmask=0022"
      "dmask=0022"
    ];
  };
  # Zelda is Linux-only here: no Windows partitions or old resume settings.
  btrfsOptions = {
    marin = [ ];
    zelda = [
      "compress=zstd:4"
      "ssd"
      "relatime"
      "discard=async"
    ];
    link = [
      "compress=zstd:3"
      "relatime"
      "ssd"
      "discard=async"
      "space_cache"
    ];
  };
  mountOptions = btrfsOptions.${host};

  # Link is OS-only, not an install-ready layout: /nix, data and swap are
  # on other disks and must be handled separately before installation.
  btrfs = {
    type = "btrfs";
    subvolumes = {
      ${if isLink then "@nixos" else "@"} = {
        mountpoint = "/";
        inherit mountOptions;
      };
      "@home" = {
        mountpoint = "/home";
        inherit mountOptions;
      };
    }
    // lib.optionalAttrs needsSwap {
      "@swap" = {
        mountpoint = "/swap";
        swap.swapfile = {
          path = "swapfile";
          size = swapSize;
        };
      };
    };
  }
  // lib.optionalAttrs isLink {
    extraArgs = [
      "-L"
      "Linux"
    ];
  };

  disk = {
    type = "disk";
    inherit device;
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          type = "EF00";
          size = espSize;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = if isLink then "/boot/efi" else "/boot";
            mountOptions = espOptions.${host} or [ "defaults" ];
          };
        };
        root = {
          size = "100%";
          content =
            if host == "iot" then
              {
                type = "filesystem";
                format = "ext4";
                mountpoint = "/";
              }
            else
              btrfs;
        };
      };
    };
  };
in
if
  !builtins.elem host [
    "iot"
    "marin"
    "zelda"
    "link"
    "impa"
  ]
then
  throw "recovery-disko: unsupported host"
else if
  !builtins.isString device
  || builtins.match "/dev/disk/by-id/[a-zA-Z0-9][a-zA-Z0-9._:+-]*" device == null
  || builtins.match ".*-part[0-9]+" device != null
then
  throw "recovery-disko: expected a whole disk under /dev/disk/by-id"
else if confirm != "ERASE ${host} ${device}" then
  throw "recovery-disko: destructive confirmation must be ERASE <host> <device>"
else if !validSize espSize then
  throw "recovery-disko: espSize must be a positive integer suffixed M or G"
else if needsSwap && !validSize swapSize then
  throw "recovery-disko: swapSize must be a positive integer suffixed M or G"
else if !needsSwap && swapSize != null then
  throw "recovery-disko: swapSize is only supported for marin and zelda"
else
  {
    disko.devices.disk.${host} =
      if host == "impa" then
        lib.recursiveUpdate impa.config.disko.devices.disk.impa {
          content.partitions.ESP.size = espSize;
        }
      else
        disk;
  }
