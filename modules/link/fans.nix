_: {
  configurations.nixos.link.module =
    { config, ... }:
    {
      boot = {
        # depmod prefers the external IT8688 driver in updates/ over stock Zen's it87.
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
