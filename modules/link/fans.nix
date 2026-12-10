_: {
  configurations.nixos.link.module =
    { config, lib, ... }:
    {
      boot = {
        # Keep the external driver's Gigabyte MMIO/PWM support without
        # installing a second it87.ko from the stock Zen kernel.
        kernelPatches = [
          {
            name = "disable-in-tree-it87";
            patch = null;
            structuredExtraConfig.SENSORS_IT87 = lib.kernel.no;
          }
        ];
        extraModulePackages = [ config.boot.kernelPackages.it87 ];
        kernelModules = [ "it87" ];
        # Keep detection authoritative: no force_id or polarity correction.
        # MMIO enables upstream's DMI/SIV-gated Gigabyte control workarounds.
        # rgb.nix already supplies acpi_enforce_resources=lax.
        extraModprobeConfig = ''
          options it87 mmio=1
        '';
      };
    };
}
