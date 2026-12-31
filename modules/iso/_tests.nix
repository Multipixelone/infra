# From the repo root, with the recovery sources and docs staged:
# nix eval --impure --file modules/iso/_tests.nix
let
  inputs = import ../../.tack // {
    self = fetchGit (toString ../..);
  };
  inherit (inputs.nixpkgs) lib;
  recovery = (import ./mounts.nix).flake.modules.nixos.recoveryMounts { inherit lib; };
  bundle = (import ./bundle.nix { inherit inputs lib; }).flake.modules.nixos.recoveryBundle {
    pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  };
  reference = bundle.environment.etc.nixos.source;
  inventory = builtins.fromJSON recovery.environment.etc."recovery/filesystems.json".text;
  units = recovery.systemd.mounts;
  sorted = builtins.sort builtins.lessThan;
  checkRoot =
    host: fsType: options:
    let
      unit = lib.findSingle (
        m: m.where == "/mnt/recovery/${host}"
      ) (throw "Missing ${host} mount") (throw "Duplicate ${host} mount") units;
      root = inventory.${host}."/";
      args = {
        inherit lib;
        config = { };
        pkgs = { };
      };
      hardware = (import ../${host}/hardware-configuration.nix args).configurations.nixos.${host}.module;
    in
    assert unit.what == (hardware args).fileSystems."/".device;
    assert
      builtins.match "/dev/disk/by-uuid/[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}" unit.what
      != null;
    assert unit.what == root.device && unit.type == fsType && root.fsType == fsType;
    assert fsType != "btrfs" || root.subvol == "@";
    assert sorted (lib.splitString "," unit.options) == sorted (lib.splitString "," options);
    assert unit.wantedBy == [ ] && (unit.requiredBy or [ ]) == [ ];
    assert !unit.unitConfig.DefaultDependencies;
    true;
in
assert builtins.length units == 3;
assert (recovery.systemd.automounts or [ ]) == [ ];
assert checkRoot "iot" "ext4" "ro,nosuid,nodev,noexec,noload";
assert checkRoot "marin" "btrfs" "ro,nosuid,nodev,noexec,rescue=nologreplay,subvol=@";
assert checkRoot "zelda" "btrfs" "ro,nosuid,nodev,noexec,rescue=nologreplay,subvol=@";

# Label-only and provisioning layouts are identification hints, not mount sources.
assert
  builtins.attrNames inventory == [
    "impa"
    "iot"
    "link"
    "marin"
    "zelda"
  ];
assert inventory.link."/".device == "/dev/disk/by-label/Linux";
assert inventory.link."/nix".device == "/dev/disk/by-label/TeraData";
assert inventory.link."/boot/efi".fsType == "vfat";
assert inventory.impa."/".subvol == "@root" && inventory.impa."/nix".subvol == "@nix";
assert lib.all (fs: !(fs ? device)) (builtins.attrValues inventory.impa);
assert inventory.zelda."/home".subvol == "@home";

# Exercise the actual Git-source filter, not a checkout missing the reports.
assert builtins.pathExists "${inputs.self.outPath}/modules/link/facter.json";
assert lib.all (path: baseNameOf path != "facter.json") (
  lib.filesystem.listFilesRecursive reference
);
assert lib.all (file: builtins.pathExists "${reference}/${file}") [
  "docs/recovery.md"
  "modules/link/hardware-configuration.nix"
  "flake.nix"
  ".tack/default.nix"
  ".tack/pins.toml"
  ".tack/pins.lock.json"
];
true
