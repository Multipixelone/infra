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
    in
    {
      home-manager.users.tunnel = {
        systemd.user.services.ledfx = {
          Unit.Description = "ledfx light control";
          Install.WantedBy = [ "graphical-session.target" ];
          Service = {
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
          Service = {
            Environment = [ "PYTHONPATH=${bedroom}" ];
            ExecStart = "${controllerPython}/bin/python3 -B -sP ${./bedroom_controller.py}";
            Restart = "on-failure";
            RestartSec = 10;
          };
        };
      };
    };
}
