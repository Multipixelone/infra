_: {
  configurations.nixos.link.module =
    { config, lib, ... }:
    {
      # depmod can replace a stock module with an external one in modules.dep,
      # so the modules.order line count is not a boundary between the two.
      nixpkgs.overlays = [
        (_final: prev: {
          aggregateModules =
            modules:
            (prev.aggregateModules modules).overrideAttrs (
              old:
              let
                oldMerge = ''
                  sed "1,$(wc -l < modules.order)d; s/\.ko.*/.ko.cer/" modules.dep \
                          | xargs -d'\n' cat >> modules.cer'';
                # Stock modules are already covered by the kernel's modules.cer.
                # Append each available sidecar for a module selected by depmod once.
                mergeSidecars = ''
                  sed -nE 's/^([^:]+\.ko)(\.[^/:]+)?:.*/\1.cer/p' modules.dep \
                      | LC_ALL=C sort -u \
                      | while IFS= read -r cert; do
                          if [[ -f "$cert" ]]; then
                              cat -- "$cert" || exit 1
                          fi
                        done >> modules.cer'';
              in
              {
                postBuild =
                  if lib.hasInfix oldMerge old.postBuild then
                    lib.replaceStrings [ oldMerge ] [ mergeSidecars ] old.postBuild
                  else
                    throw "Link: nixpkgs changed the kernel module certificate merge; revisit the overlay in modules/link/fans.nix";
              }
            );
        })
      ];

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
