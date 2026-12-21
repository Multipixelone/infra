{ config, ... }:
let
  inherit (config.flake.meta.owner) username;
  link = config.hosts.link;
in
{
  configurations.darwin.hylia.module.home-manager.users.${username} =
    { config, ... }:
    let
      hostAlias = "link";
      knownHostsPath = ".ssh/known_hosts.today-link";
    in
    {
      home.file.${knownHostsPath}.text = "${hostAlias} ${link.sshHostKey}\n";

      programs.today = {
        enable = true;
        firefoxNativeMessaging.enable = true;
        starship.enable = true;
        zellij.enable = true;
        darwinForward = {
          enable = true;
          inherit hostAlias;
          hostName = link.wireguard.ipv4Address;
          user = username;
          # Use the fleet host identity convention from modules/ssh.nix.
          identityFile = "${config.home.homeDirectory}/.ssh/keys/id_ed25519";
          knownHostsFile = "${config.home.homeDirectory}/${knownHostsPath}";
        };
      };
    };
}
