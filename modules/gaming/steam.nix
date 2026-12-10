{ inputs, ... }:
{
  tack.inputs.steam-easygrid = {
    url = "github:luthor112/steam-easygrid";
    type = "fetch";
    group = "steam-integrations";
  };
  nixpkgs.config.allowUnfreePackages = [
    "steam"
    "steam-unwrapped"
    "steam-with-millennium"
  ];
  flake.modules = {
    nixos.gaming =
      { pkgs, ... }:
      {
        imports = [
          inputs.nix-gaming.nixosModules.platformOptimizations
        ];
        hardware = {
          steam-hardware.enable = true;
          graphics = {
            # 32 bit support
            enable32Bit = true;
          };
        };

        programs.steam = {
          enable = true;
          package = pkgs.steamWithMillennium.override {
            extraProfile = ''
              # Fixes timezones
              unset TZ
            '';
            extraPkgs =
              pkgs: with pkgs; [
                libxcursor
                libxi
                libxinerama
                libxscrnsaver
                libpng
                libpulseaudio
                libvorbis
                stdenv.cc.cc.lib
                libkrb5
                keyutils
                # Steam VR
                procps
                usbutils
              ];
          };
          localNetworkGameTransfers.openFirewall = true;
          platformOptimizations.enable = true;
          extraCompatPackages = with pkgs; [
            proton-ge-bin
          ];

        };
      };
    homeManager.gaming = {
      xdg = {
        dataFile."millenium/plugins/steam-easygrid".source = inputs.steam-easygrid;
        configFile."millenium/config.json".text = ''
          {
            "general": {
              "accentColor": "DEFAULT_ACCENT_COLOR",
              "checkForMillenniumUpdates": false,
              "checkForPluginAndThemeUpdates": false,
              "injectCSS": true,
              "injectJavascript": true,
              "millenniumUpdateChannel": "stable",
              "onMillenniumUpdate": 1,
              "shouldShowThemePluginUpdateNotifications": true
            },
            "misc": {
              "hasShownWelcomeModal": true
            },
            "notifications": {
              "showNotifications": true,
              "showPluginNotifications": true,
              "showUpdateNotifications": true
            },
            "plugins": {
              "enabledPlugins": [
                "steam-easygrid"
              ]
            },
            "themes": {
              "activeTheme": "default",
              "allowedScripts": true,
              "allowedStyles": true
            }
          }
        '';
      };
    };
  };
}
