{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (inputs) self;
  revision = self.rev or self.dirtyRev or "unknown";
  iso = config.flake.nixosConfigurations.iso.config;
  # Keep this sibling outside nixosConfigurations and packages: both feed CI checks.
  netboot = (lib.nixosSystem { modules = [ config.flake.modules.nixos.recoveryNetboot ]; }).config;
  build = netboot.system.build;
  # Upstream's iPXE script uses this relative kernel name, initrd and the
  # init= path of the same toplevel embedded in netbootRamdisk.
  kernelName = netboot.boot.kernelPackages.kernel.target;
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      release = "recovery-${system}-${revision}";
    in
    {
      legacyPackages = lib.optionalAttrs (system == "x86_64-linux") {
        recovery-release = pkgs.runCommand release { } ''
          mkdir -p "$out/${release}"
          cd "$out/${release}"
          cp ${iso.system.build.isoImage}/${iso.image.filePath} recovery.iso
          cp ${build.kernel}/${netboot.system.boot.loader.kernelFile} ${kernelName}
          cp ${build.netbootRamdisk}/initrd initrd
          cp ${build.netbootIpxeScript}/netboot.ipxe netboot.ipxe
          sha256sum recovery.iso ${kernelName} initrd netboot.ipxe > SHA256SUMS
        '';
      };
    };
}
