{
  flake.modules.homeManager = {
    base =
      { pkgs, lib, ... }:
      {
        home.packages =
          (with pkgs; [
            just
            devenv
          ])
          # Linux-only hardware/perf tooling.
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux (
            with pkgs;
            [
              sysstat
              i2c-tools
              lm_sensors
              ethtool
              pciutils
              usbutils
            ]
          );
      };
    desktop =
      { pkgs, ... }:
      {
        home.packages = with pkgs; [
          kubectl
          flyctl
        ];
      };
  };
}
