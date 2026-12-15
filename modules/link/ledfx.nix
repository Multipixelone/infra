{
  lib,
  ...
}:
{
  # Offline review only: no service override or access to the user configuration.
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
      # Patch the pinned Python package, retaining its normal wrapper and dependencies.
      bedroomLedfx =
        assert pkgs.ledfx.version == "2.2.1";
        pkgs.ledfx.overrideAttrs (old: {
          postInstall = (old.postInstall or "") + ''
            ledfx="$out/${pkgs.python3.sitePackages}/ledfx"
            install -m 644 ${./bedroom.py} "$ledfx/effects/bedroom.py"
            install -m 644 ${./bedroom_controller.py} "$ledfx/bedroom_controller.py"

            substituteInPlace "$ledfx/core.py" \
              --replace-fail '        self.integrations.create_from_config(self.config["integrations"])' \
              $'        from ledfx.bedroom_controller import start as start_bedroom\n\n        start_bedroom(self)\n        self.integrations.create_from_config(self.config["integrations"])'
            substituteInPlace "$ledfx/virtuals.py" \
              --replace-fail '            # Pre-check: skip effect restore if the virtual has no valid' \
              $'            if new_virtual.id == "room-lights":\n                new_virtual._bedroom_managed = True\n                new_virtual._paused = pause_all\n                continue\n\n            # Pre-check: skip effect restore if the virtual has no valid' \
              --replace-fail '        # Get and process active effect frame' \
              $'        if self.id == "room-lights":\n            controller = getattr(self, "_bedroom_controller", None)\n            return controller.assemble_frame() if controller is not None else None\n\n        # Get and process active effect frame' \
              --replace-fail '        # Where we update oneshots' \
              $'        if self.id == "room-lights":\n            controller = getattr(self, "_bedroom_controller", None)\n            if controller is not None:\n                controller.flush(pixels)\n            return\n\n        # Where we update oneshots'
          '';
        });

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
            ExecStart = lib.getExe (if config.bedroomLighting.enable then bedroomLedfx else pkgs.ledfx);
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
