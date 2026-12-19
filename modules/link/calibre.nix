{
  config,
  inputs,
  lib,
  ...
}:
let
  # Shared by services.calibre-web and the publication route below; the route is
  # resolved at flake level, where the NixOS module's own config is out of
  # scope, so the port cannot be read back from services.calibre-web. Set
  # explicitly rather than relying on the nixpkgs default so the two cannot
  # drift apart.
  webPort = 8083;
in
{
  tack.inputs.calibre-plugins = {
    url = "github:nydragon/calibre-plugins";
    group = "reading-research";
  };
  flake.modules.homeManager.gui =
    { pkgs, lib, ... }:
    let
      pluginPkgs = inputs.calibre-plugins.packages.${pkgs.stdenv.hostPlatform.system};
      # The upstream flake patches the ACSM plugin to hardcode the
      # ACSM_LIBCRYPTO/ACSM_LIBSSL defaults to the NixOS OpenSSL paths. That
      # makes the plugin call oscrypto.use_openssl() during initialization,
      # which oscrypto rejects once any part of oscrypto has already been
      # imported, so re-installing the plugin over an existing installation
      # aborts with "Another part of oscrypto has already been imported, unable
      # to force use of OpenSSL". The oscrypto fork the flake bundles already
      # hardcodes the OpenSSL library path in its cffi/ctypes loaders, so the
      # extra patch is redundant; drop it so use_openssl() is never called.
      acsmPlugin = pluginPkgs.acsm-calibre-plugin.overrideAttrs (_: {
        postPatch = "";
      });
    in
    {
      home.packages = [ pkgs.calibre ];
      xdg.mimeApps.defaultApplications."application/epub+zip" = [ "calibre-ebook-viewer.desktop" ];
      home.activation.installCalibrePlugins = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        plugin_hash="${acsmPlugin}${pluginPkgs.dedrm-plugin}"
        marker="$HOME/.config/calibre/.plugins-installed-hash"
        if [ ! -f "$marker" ] || [ "$(cat "$marker")" != "$plugin_hash" ]; then
          ok=1
          for plugin in ${acsmPlugin} ${pluginPkgs.dedrm-plugin}; do
            # Plugin install is optional provisioning; a failure must not abort
            # the rest of Home Manager activation, and must not be recorded as
            # a successful install.
            if ! $DRY_RUN_CMD ${lib.getExe' pkgs.calibre "calibre-customize"} -a "$plugin"; then
              ok=0
              warnEcho "Calibre plugin install failed (will retry next activation): $plugin"
            fi
          done
          # Record success only when every plugin installed, so a partial or
          # failed run is retried rather than silently marked done. Skip the
          # marker on a dry run, where $DRY_RUN_CMD echoes commands instead of
          # running them.
          if [ "$ok" = 1 ] && [ -z "$DRY_RUN_CMD" ]; then
            echo -n "$plugin_hash" > "$marker"
          fi
        fi
      '';
    };

  # Published as calibre.nyc.finnrut.is (internal only). Defined here rather
  # than in modules/service-publication/registry.nix so the listen port has one
  # source of truth.
  servicePublication.applications.calibre = {
    site = "nyc";
    homepage = {
      name = "Calibre-Web";
      group = "Media";
      description = "Ebook library and reader";
      icon = "calibre-web";
    };
    routes.root = {
      backend = {
        host = "link";
        port = webPort;
      };
      health = {
        # / answers 302 to the login form; the form itself is the unauthenticated
        # page that proves the app rendered. Confirmed 200 against the running
        # service.
        path = "/login";
        expectedStatuses = [ 200 ];
        timeoutSeconds = 8;
      };
    };
  };

  configurations.nixos.link.module =
    let
      username = config.flake.meta.owner.username;
      libraryLink = "/home/${username}/calibre-library";
    in
    {
      # Symlink avoids spaces-in-path issues with systemd ReadWritePaths
      systemd.tmpfiles.rules = [
        "L+ ${libraryLink} - - - - /home/${username}/Calibre Library"
      ];
      services.calibre-web = {
        enable = true;
        user = username;
        group = "users";
        listen = {
          ip = "0.0.0.0";
          port = webPort;
        };
        openFirewall = true;
        options = {
          calibreLibrary = libraryLink;
          enableBookUploading = true;
        };
      };
      systemd.services.calibre-web.serviceConfig.ProtectHome = lib.mkForce "read-only";
    };
}
