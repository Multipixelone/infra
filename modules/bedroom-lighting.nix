{
  configurations.nixos =
    let
      bedroom =
        { lib, ... }:
        {
          options.bedroomLighting.enable = lib.mkEnableOption "coordinated bedroom lighting";
        };
    in
    {
      link.module = {
        imports = [ bedroom ];
        bedroomLighting.enable = true;
      };
      iot.module = {
        imports = [ bedroom ];
        bedroomLighting.enable = true;
      };
    };
}
