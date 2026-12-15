{
  # One switch for both hosts. Leave the provisional palettes and transport
  # disconnected until visual review and coordinated activation.
  configurations.nixos =
    let
      bedroom =
        { lib, ... }:
        {
          options.bedroomLighting.enable = lib.mkEnableOption "coordinated bedroom lighting";
        };
    in
    {
      link.module = bedroom;
      iot.module = bedroom;
    };
}
