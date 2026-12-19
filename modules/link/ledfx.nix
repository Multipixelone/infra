{ lib, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      python = pkgs.python3.withPackages (_: pkgs.ledfx.dependencies);
    in
    {
      packages.bedroom-preview = pkgs.writeShellScriptBin "bedroom-preview" ''
        export PYTHONPATH=${pkgs.ledfx}/${pkgs.python3.sitePackages}:${pkgs.writeTextDir "bedroom.py" (builtins.readFile ./bedroom.py)}
        exec ${python}/bin/python3 -B -sP ${./bedroom_preview.py} "$@"
      '';
    };

  configurations.nixos.link.module =
    { config, pkgs, ... }:
    let
      controllerPython = pkgs.python3.withPackages (ps: [ ps.websockets ]);
      bedroom = pkgs.writeTextDir "bedroom.py" (builtins.readFile ./bedroom.py);
      # Only expose PipeWire to LedFx so saved ALSA indexes can't select a hardware mic.
      alsaConfig = pkgs.writeText "ledfx-alsa.conf" ''
        </etc/alsa/conf.d/49-pipewire-modules.conf>
        pcm.!default {
            type pipewire
            hint { show on description "LedFx monitor" }
        }
      '';
      lightingSlice = {
        CPUWeight = 10;
        IOWeight = 10;
      };
      lightingService = {
        Slice = "lighting.slice";
        Nice = 10;
        OOMScoreAdjust = 900;
      };
    in
    {
      systemd = lib.mkIf config.services.hardware.openrgb.enable {
        slices.lighting = {
          description = "System lighting services";
          sliceConfig = lightingSlice // {
            MemoryMax = "512M";
            MemorySwapMax = "64M";
          };
        };
        services.openrgb.serviceConfig = lightingService;
      };

      home-manager.users.tunnel = {
        systemd.user.slices.lighting = {
          Unit.Description = "User lighting services";
          Slice = lightingSlice // {
            MemoryMax = "2560M";
            MemorySwapMax = "256M";
          };
        };
        systemd.user.services.ledfx = {
          Unit = {
            Description = "ledfx light control";
            # Restart with PipeWire so LedFx doesn't keep a stale ALSA capture stream.
            After = [ "pipewire.service" ];
            PartOf = [ "pipewire.service" ];
            Wants = [ "pipewire.service" ];
            StartLimitIntervalSec = "10min";
            StartLimitBurst = 5;
          };
          Install.WantedBy = [ "graphical-session.target" ];
          Service = lightingService // {
            MemoryHigh = "1G";
            MemoryMax = "2G";
            MemorySwapMax = "128M";
            Restart = "on-failure";
            RestartSec = "10s";
            RestartSteps = 4;
            RestartMaxDelaySec = "1min";
            ExecStart = lib.getExe pkgs.ledfx;
            Environment = [
              "ALSA_CONFIG_PATH=${alsaConfig}"
              # Follow the default sink's monitor instead of restoring an old input.
              ''"PIPEWIRE_ALSA={ stream.capture.sink = true state.restore-target = false }"''
            ];
          };
        };
        systemd.user.services.bedroom-lighting = lib.mkIf (config.bedroomLighting.enable or false) {
          Unit = {
            Description = "Bedroom scenes via the stock LedFx virtual API";
            After = [ "ledfx.service" ];
            PartOf = [ "ledfx.service" ];
          };
          Install.WantedBy = [ "ledfx.service" ];
          Service = lightingService // {
            Environment = [ "PYTHONPATH=${bedroom}" ];
            ExecStart = "${controllerPython}/bin/python3 -B -sP ${./bedroom_controller.py}";
            Restart = "on-failure";
            RestartSec = 10;
          };
        };
      };
    };
}
