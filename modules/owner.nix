{ config, ... }:
{
  flake = {
    meta.owner = {
      email = "me@finnrut.is";
      name = "Finn Rutis";
      username = "tunnel";
    };

    modules = {
      nixos.interactive = {
        users.users.${config.flake.meta.owner.username} = {
          isNormalUser = true;
          initialPassword = "";
        };
      };

      nixos.base = {
        users.users.${config.flake.meta.owner.username} = {
          # required options for quadlet-nix
          linger = true; # start pods before user logs in
          autoSubUidGidRange = true;
          extraGroups = [ "input" ];
        };

        nix.settings.trusted-users = [ config.flake.meta.owner.username ];

        systemd.tmpfiles.rules = [
          "L /var/lib/AccountsService/icons/${config.flake.meta.owner.username} - - - - ${./Finn.jpg}"
        ];
      };

      darwin.base =
        { pkgs, ... }:
        {
          users.users.${config.flake.meta.owner.username} = {
            home = "/Users/${config.flake.meta.owner.username}";
            shell = pkgs.zsh;
          };
        };
    };
  };
}
