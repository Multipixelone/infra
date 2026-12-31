# nix eval --impure --file modules/iso/_disko-tests.nix
# Evaluation only: instantiate Disko scripts, never build or run them.
let
  inputs = import ../../.tack;
  inherit (inputs.nixpkgs) lib;
  layout = import ../../lib/recovery-disko.nix;
  target = "/dev/disk/by-id/ata-RECOVERY_TEST_ONLY";
  request = host: device: {
    inherit lib host device;
    confirm = "ERASE ${host} ${device}";
    espSize = "768M";
  };
  marin = request "marin" target // {
    swapSize = "8G";
  };
  zelda = request "zelda" target // {
    swapSize = "16G";
  };
  link = request "link" target;
  impa = request "impa" target;
  iot = request "iot" target;

  # Compare exact mount sets, including Btrfs selectors but not NixOS defaults.
  profile = builtins.mapAttrs (
    _: fs: [ fs.fsType ] ++ builtins.filter (lib.hasPrefix "subvol=") fs.options
  );
  boot = [ "vfat" ];
  volume = name: [
    "btrfs"
    "subvol=${name}"
  ];
  withSwap = {
    "/" = volume "@";
    "/boot" = boot;
    "/home" = volume "@home";
    "/swap" = volume "@swap";
  };
  check =
    args: mounts: swaps:
    let
      inherit
        (inputs.nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            inputs.disko.nixosModules.disko
            (layout args)
          ];
        })
        config
        ;
      inherit (config.system) build;
      disks = builtins.attrValues config.disko.devices.disk;
      disk = builtins.head disks;
      inherit (disk.content) partitions;
    in
    assert builtins.length disks == 1 && disk.device == target;
    assert disk.content.type == "gpt";
    assert
      builtins.attrNames partitions == [
        "ESP"
        "root"
      ];
    assert partitions.ESP.type == "EF00" && partitions.ESP.size == args.espSize;
    assert profile config.fileSystems == mounts;
    assert map (swap: swap.device) config.swapDevices == swaps;
    assert
      swaps == [ ] || partitions.root.content.subvolumes."@swap".swap.swapfile.size == args.swapSize;
    assert lib.all (script: lib.hasSuffix ".drv" script.drvPath) [
      build.destroyScript
      build.formatScript
      build.mountScript
      build.diskoScript
    ];
    true;

  # Rejection must come from the constructor, not an unrelated module error.
  rejected = args: !(builtins.tryEval (layout args)).success;
in
assert check iot {
  "/" = [ "ext4" ];
  "/boot" = boot;
} [ ];
assert check marin withSwap [ "/swap/swapfile" ];
assert check zelda withSwap [ "/swap/swapfile" ];
# Link's /nix, data and swap belong to other disks, not this OS layout.
assert check link {
  "/" = volume "@nixos";
  "/boot/efi" = boot;
  "/home" = volume "@home";
} [ ];
# Impa's first-boot module, not Disko, owns the swapfile.
assert check impa (
  withSwap
  // {
    "/" = volume "@root";
    "/nix" = volume "@nix";
  }
) [ ];
assert rejected (iot // { confirm = ""; });
assert rejected (iot // { inherit (link) confirm; });
assert rejected (impa // { confirm = "ERASE impa ${target}-other"; });
assert rejected (request "iot" "${target}-part10");
assert rejected (request "iot" "/dev/RECOVERY_TEST_ONLY");
assert rejected (request "unknown" target);
assert rejected (iot // { espSize = "0M"; });
assert rejected (impa // { espSize = "100%"; });
assert rejected (request "marin" target);
assert rejected (zelda // { swapSize = "16"; });
assert rejected (link // { swapSize = "8G"; });
true
