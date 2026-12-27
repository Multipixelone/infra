{ config, ... }:
let
  # OpenCode's default service port; shared by the daemon and its publication.
  port = 49374;
  hostname = "0.0.0.0";
  publicUrl = "https://${config.flake.servicePublicationInventory.applications.opencode.canonical}";
in
{
  # Published as opencode.nyc.finnrut.is (internal only), instead of the
  # internet-facing OpenTunnel relay behind `opencode pair --remote`. The
  # service-publication firewall narrows the backend port to the proxy, and
  # OpenCode still requires its own password or a paired session.
  servicePublication.applications.opencode = {
    site = "nyc";
    homepage = {
      name = "OpenCode";
      group = "AI";
      description = "Coding agent sessions on Link";
      icon = "mdi-code-braces";
    };
    # Session events stream over SSE and terminals over WebSockets; both can
    # sit idle for a long time. Prompts may carry large attachments.
    nginx.extraConfig = ''
      client_max_body_size 100M;
      proxy_buffering off;
      proxy_request_buffering off;
      proxy_read_timeout 1h;
      proxy_send_timeout 1h;
    '';
    routes.root = {
      backend = {
        host = "link";
        inherit port;
      };
      health = {
        # The web UI shell is served without credentials; /api answers 401.
        path = "/";
        expectedStatuses = [ 200 ];
        timeoutSeconds = 8;
      };
    };
  };

  configurations.nixos.link.module.home-manager.users.${config.flake.meta.owner.username} =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      options.opencodeSystemd.package = lib.mkOption {
        type = lib.types.package;
        internal = true;
        readOnly = true;
        default = pkgs.opencode.overrideAttrs (
          old:
          let
            # nixpkgs builds without the web UI (NixOS/nixpkgs#607511), so take
            # its assets from the matching official release. The version in the
            # name gives each release its own store path: an upgrade fails on the
            # hash below instead of silently reusing the previous assets.
            release = pkgs.fetchurl {
              name = "opencode-linux-x64-${old.version}.tar.gz";
              url = "https://github.com/anomalyco/opencode/releases/download/v${old.version}/opencode-linux-x64.tar.gz";
              hash = "sha256-Uoyo8x4SYKwS46GJgidjf+xSVP0ChvC1bb50C4uochc=";
            };
            # The release executable is only read as data, never run.
            webAssets =
              pkgs.runCommand "opencode-web-assets-${old.version}" { nativeBuildInputs = [ pkgs.nodejs ]; }
                ''
                  tar -xzOf ${release} opencode > opencode.bin
                  node ${./opencode-web-assets.mjs} opencode.bin "$out"
                '';
          in
          {
            # Build-time only: the build embeds these assets in the executable.
            env = old.env // {
              OPENCODE_WEB_DIR = webAssets;
            };

            # Place only the shared daemon in the slice; the scope execs the
            # daemon in place with its inherited environment and native lifecycle.
            # The bind flags override service.json, which stays mutable because
            # OpenCode keeps its generated password there.
            postPatch = (old.postPatch or "") + ''
              substituteInPlace packages/cli/src/services/service-config.ts \
                --replace-fail 'command: [...selfCommand(), "serve", "--service"],' \
                'command: ["${lib.getExe' pkgs.systemd "systemd-run"}", "--user", "--scope", "--slice=ai.slice", "--quiet", "--collect", "--", ...selfCommand(), "serve", "--service", "--hostname", "${hostname}", "--port", "${toString port}"],'

              # nixpkgs' buildPhase hardcodes --skip-web-ui.
              substituteInPlace packages/cli/script/build.ts \
                --replace-fail 'const skipWebUi = process.argv.includes("--skip-web-ui")' \
                'const skipWebUi = false'
            '';
          }
        );
      };

      config = {
        # Override the shared package without competing with the Honcho wrapper.
        programs.opencode.package = lib.mkOverride 90 config.opencodeSystemd.package;

        # Start the shared daemon at boot so it is reachable before any local
        # client runs. It exits cleanly when a client-started daemon already
        # owns the port, so only failures are restarted.
        systemd.user.services.opencode = {
          Unit = {
            Description = "OpenCode shared server";
            # The package wrapper needs the decrypted Honcho token.
            After = [ "agenix.service" ];
            # A switch must not kill running sessions; `opencode service
            # restart` picks up a new version.
            X-SwitchMethod = "keep-old";
          };
          Service = {
            Slice = "ai.slice";
            # Login shell: tools run by the daemon need the full user PATH, which
            # the lingering user manager lacks at boot.
            ExecStart = "${lib.getExe config.programs.fish.package} --login -c 'exec ${lib.getExe' config.programs.opencode.package "opencode"} serve --service --hostname ${hostname} --port ${toString port}'";
            # PARALLEL_API_KEY for the websearch MCP server. Shell-started
            # daemons inherit it from fish instead.
            EnvironmentFile = "-${config.age.secrets.parallel.path}";
            Restart = "on-failure";
            RestartSec = "10s";
            # Persistent terminals outlive a server restart by design.
            KillMode = "process";
          };
          Install.WantedBy = [ "default.target" ];
        };

        # The daemon only knows its LAN addresses, which the firewall blocks.
        programs.fish.shellAliases.ocpair = "opencode pair --url ${publicUrl}";
      };
    };
}
