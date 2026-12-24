{ inputs, ... }:
{
  tack.inputs.razer-control = {
    url = "github:encomjp/razer-control-revived";
    group = "platform-hardware";
    follows.nixpkgs = "nixpkgs";
  };
  configurations.nixos.zelda.module = {
    imports = [ inputs.razer-control.nixosModules.default ];
    services.razer-laptop-control.enable = true;
    # Upstream's module does not restart the daemon if it crashes.
    systemd.user.services.razerdaemon.serviceConfig.Restart = "on-failure";
  };
}
