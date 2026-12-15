{
  lib,
  ...
}:
{
  configurations.nixos.link.module =
    { pkgs, ... }:
    let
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
      };
    };
}
