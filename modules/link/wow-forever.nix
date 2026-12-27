{ config, ... }:
let
  inherit (config.flake.meta.owner) username;
in
{
  nixpkgs.config.allowUnfreePackages = [ "wowup-cf" ];

  configurations.nixos.link.module.home-manager.users.${username} =
    { pkgs, ... }:
    let
      root = "$HOME/Games/wow-forever";
      launcher = pkgs.writeShellApplication {
        name = "wow-forever";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.umu-launcher
        ];
        text = ''
          root="${root}"
          export WINEPREFIX="$root/prefix"
          export PROTONPATH="''${PROTONPATH:-GE-Proton}"
          battle_net="$WINEPREFIX/drive_c/Program Files (x86)/Battle.net/Battle.net Launcher.exe"

          if [[ ''${1:-} == --install ]]; then
            if [[ $# != 2 || ! -f $2 ]]; then
              echo 'Usage: wow-forever --install /path/to/Battle.net-Setup.exe' >&2
              exit 2
            fi
            mkdir -p "$root/games"
            exec umu-run "$2"
          fi

          if [[ ! -f "$battle_net" ]]; then
            echo 'Download Battle.net from https://download.battle.net/ and run:' >&2
            echo '  wow-forever --install ~/Downloads/Battle.net-Setup.exe' >&2
            exit 1
          fi
          exec umu-run "$battle_net" "$@"
        '';
      };
      addons = pkgs.writeShellApplication {
        name = "wowup-cf";
        text = ''
          client="${root}/games/World of Warcraft/_forever_"
          if [[ ''${1:-} == --setup ]]; then
            shift
            if [[ ! -f "$client/Wow.exe" ]]; then
              echo "Install WoW: Forever first. Expected: $client/Wow.exe" >&2
              exit 1
            fi
            printf '%s' "$client/Wow.exe" | ${pkgs.wl-clipboard}/bin/wl-copy
            echo 'Wow.exe path copied. In Options → Clients → Add New, press Ctrl+L and paste.'
          fi
          if [[ -d "$client" ]]; then
            cd "$client"
          fi
          exec ${pkgs.wowup-cf}/bin/wowup-cf "$@"
        '';
      };
    in
    {
      home.packages = [
        launcher
        addons
      ];
      xdg.desktopEntries.wowup-cf = {
        name = "WowUp-CF (Forever Addons)";
        exec = "${addons}/bin/wowup-cf";
        categories = [ "Game" ];
        terminal = false;
      };
      xdg.desktopEntries.wow-forever = {
        name = "World of Warcraft: Forever (Battle.net)";
        exec = "${launcher}/bin/wow-forever";
        categories = [ "Game" ];
        terminal = false;
      };
    };
}
