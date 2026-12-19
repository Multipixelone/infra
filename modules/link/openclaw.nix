{
  inputs,
  lib,
  rootPath,
  ...
}:
let
  agentmail-scripts = ./agentmail-scripts;
in
{
  configurations.nixos.link.module =
    {
      config,
      pkgs,
      ...
    }:
    let
      # --- Python environments ------------------------------------------------

      # Use the default set. `python3` is 3.14 at this pin, which is what Hydra
      # actually builds — `python312Packages` is a side set that is largely
      # uncached, so pinning to it means compiling the whole scientific closure
      # from source (and tripping over flaky test suites like syrupy's on the
      # way). Every dep here substitutes on 3.14. The wrappers below still scrub
      # the PYTHON* env that HA's systemd service leaks.
      agentmail-pkg = pkgs.python3Packages.callPackage "${rootPath}/pkgs/agentmail" { };

      pyEnv = pkgs.python3.withPackages (_ps: [ agentmail-pkg ]);

      pyEnvStdlib = pkgs.python312;

      # --- AgentMail script wrappers ------------------------------------------

      checkInbox = pkgs.writeShellScriptBin "agentmail-check-inbox" ''
        unset PYTHONPATH PYTHONHOME PYTHONNOUSERSITE
        exec ${pyEnv}/bin/python3 ${agentmail-scripts}/check_inbox.py "$@"
      '';

      sendEmail = pkgs.writeShellScriptBin "agentmail-send-email" ''
        unset PYTHONPATH PYTHONHOME PYTHONNOUSERSITE
        exec ${pyEnv}/bin/python3 ${agentmail-scripts}/send_email.py "$@"
      '';

      setupWebhook = pkgs.writeShellScriptBin "agentmail-setup-webhook" ''
        unset PYTHONPATH PYTHONHOME PYTHONNOUSERSITE
        exec ${pyEnv}/bin/python3 ${agentmail-scripts}/setup_webhook.py "$@"
      '';

      # --- AgentMail runners (inject secrets at runtime) ----------------------

      checkInboxRunner = pkgs.writeShellApplication {
        name = "agentmail-check-inbox-runner";
        runtimeInputs = [ checkInbox ];
        text = ''
          AGENTMAIL_API_KEY="$(< "${config.age.secrets."agentmail-api-key".path}")"
          export AGENTMAIL_API_KEY
          exec agentmail-check-inbox "$@"
        '';
      };

      sendEmailRunner = pkgs.writeShellApplication {
        name = "agentmail-send-email-runner";
        runtimeInputs = [ sendEmail ];
        text = ''
          AGENTMAIL_API_KEY="$(< "${config.age.secrets."agentmail-api-key".path}")"
          export AGENTMAIL_API_KEY
          exec agentmail-send-email "$@"
        '';
      };

      setupWebhookRunner = pkgs.writeShellApplication {
        name = "agentmail-setup-webhook-runner";
        runtimeInputs = [ setupWebhook ];
        text = ''
          AGENTMAIL_API_KEY="$(< "${config.age.secrets."agentmail-api-key".path}")"
          export AGENTMAIL_API_KEY
          exec agentmail-setup-webhook "$@"
        '';
      };

      # --- Morning nudge time (stdlib only) ----------------------------------

      nudgeTime = pkgs.writeShellScriptBin "nudge-time" ''
        unset PYTHONPATH PYTHONHOME PYTHONNOUSERSITE
        exec ${pyEnvStdlib}/bin/python3 ${./nudge_time.py} "$@"
      '';

      # --- Notion CLI --------------------------------------------------------

      ntn = pkgs.callPackage "${rootPath}/pkgs/ntn" { };

      # --- OpenClaw gateway ---------------------------------------------------
      # Keep the npm bootstrap pinned: a bare package name resolves to `latest`
      # and would silently replace the compatible gateway on a failed check.
      openclawVersion = "2026.12.9-beta.2";
      openclawNpmSpec = "openclaw@${openclawVersion}";
      openclawPrefix = "/home/tunnel/.npm-global";
      openclawBin = "${openclawPrefix}/bin/openclaw";
      openclawStateDir = "/home/tunnel/.openclaw";
      # Use the packaged sandbox/loader wrapper, not HM's desktop flag wrapper.
      # Keep desktop overrides scoped to each child; Whisper handles Vulkan separately.
      openclawChromium = pkgs.writeShellScriptBin "openclaw-chromium" ''
        unset MANGOHUD MANGOHUD_DLSYM MANGOHUD_CONFIG MANGOHUD_CONFIGFILE
        unset NIXOS_OZONE_WL
        exec ${pkgs.ungoogled-chromium}/bin/chromium "$@"
      '';
      # Immutable GGML large-v3-turbo (MIT), 1,624,555,275 bytes. Kept in the
      # service closure; never downloaded by a mutable runtime bootstrap.
      whisperModel = pkgs.fetchurl {
        name = "ggml-large-v3-turbo.bin";
        url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/98aa99a0a9db05ae2342309f5096248665f7cba3/ggml-large-v3-turbo.bin";
        hash = "sha256-H8cPd0046xaZk6w5Huo1fvR8iHV+9y7llDh5t+jivGk=";
      };
      # The pinned Vulkan CLI already decodes OGG/Opus via built-in FFmpeg.
      # Keep only a small wrapper for explicit nonzero/missing-artifact failures,
      # private output cleanup, and transcript-free stderr diagnostics. OpenClaw
      # also falls back on empty CLI stdout; this makes the failure contract explicit.
      openclawWhisper = pkgs.writeTextFile {
        name = "openclaw-whisper";
        destination = "/bin/openclaw-whisper";
        executable = true;
        text = ''
          #!${pkgs.python3}/bin/python3 -I
        ''
        +
          builtins.replaceStrings
            [ "@WHISPER@" "@MODEL@" ]
            [ "${pkgs.whisper-cpp-vulkan}/bin/whisper-cli" "${whisperModel}" ]
            (builtins.readFile ./openclaw_whisper.py);
      };
      openclawAudioConfigPatch = pkgs.writeTextFile {
        name = "openclaw-audio-config-patch";
        destination = "/bin/openclaw-audio-config-patch";
        executable = true;
        text = ''
          #!${pkgs.python3}/bin/python3 -I
        ''
        + builtins.readFile ./openclaw_audio_config_patch.py;
      };
      # Same Parallel MCP server as modules/shell/ai/shared.nix, taken from the
      # evaluated HM definition. Headers keep the ${PARALLEL_API_KEY}
      # placeholder, which OpenClaw expands from the unit's EnvironmentFile;
      # this JSON is nonsecret and lands in the store.
      hmConfig = config.home-manager.users.tunnel;
      websearchServer = hmConfig.programs.mcp.servers.websearch;
      openclawMcpServer = pkgs.writeText "openclaw-mcp-websearch.json" (
        builtins.toJSON {
          name = "websearch";
          server = {
            inherit (websearchServer) url headers;
            transport = "streamable-http";
          };
        }
      );
      gatewayPath = lib.makeBinPath [
        openclawWhisper
        openclawChromium
        pkgs.bash
        pkgs.coreutils
        pkgs.nodejs
        pkgs.bubblewrap # Codex native read-only sandbox dependency.
      ];
      openclawGatewayBootstrap = pkgs.writeShellScript "openclaw-gateway-bootstrap" ''
        set -euo pipefail
        ${pkgs.coreutils}/bin/mkdir -p "${openclawStateDir}" "${openclawPrefix}"

        version_matches() {
          local version
          version="$("${openclawBin}" --version 2>/dev/null)" || return 1
          [[ "$version" == "OpenClaw ${openclawVersion} ("* ]]
        }

        if [ ! -x "${openclawBin}" ] || ! version_matches; then
          ${pkgs.nodejs}/bin/npm --prefix "${openclawPrefix}" install -g --allow-scripts=openclaw ${openclawNpmSpec}
        fi

        version_matches
      '';
      # OpenClaw's plugin/model workers allocate large generation trees in
      # /tmp. A crash can bypass their in-process disposal; with Restart=always
      # those stale trees otherwise accumulate once per restart.
      openclawTempCleanup = pkgs.writeShellScript "openclaw-temp-cleanup" ''
        set -euo pipefail
        ${pkgs.findutils}/bin/find /tmp -mindepth 1 -maxdepth 1 -type d -user tunnel \
          \( -name 'openclaw-plugin-build-*' -o -name 'openclaw-model-catalog-*' \) \
          -exec ${pkgs.coreutils}/bin/rm -rf -- {} +
      '';
    in
    {

      # Reuse existing secrets already used by productivity modules.
      age.secrets."gcalclient".file = "${inputs.secrets}/gcal/client.age";
      age.secrets."gcalsecret".file = "${inputs.secrets}/gcal/secret.age";
      age.secrets."todoist".file = "${inputs.secrets}/todoist.age";
      age.secrets."agentmail-api-key" = {
        file = "${inputs.secrets}/ai/agentmail.age";
        owner = "tunnel";
        group = "users";
        mode = "0400";
      };

      home-manager.users.tunnel = {
        home.file.".local/share/openclaw-whisper/ggml-large-v3-turbo.bin".source = whisperModel;
        home.packages = [
          openclawWhisper
          openclawChromium
          pkgs.nodejs
          pkgs.gogcli
          (pkgs.writeShellScriptBin "gog-bootstrap-auth" ''
            set -euo pipefail

            tmp="$(mktemp -d)"
            cleanup() { rm -rf "$tmp"; }
            trap cleanup EXIT

            client_id=$(tr -d '\r\n' < ${config.age.secrets."gcalclient".path})
            client_secret=$(tr -d '\r\n' < ${config.age.secrets."gcalsecret".path})

            cat > "$tmp/client_secret.json" <<JSONEOF
            {
              "installed": {
                "client_id": "''${client_id}",
                "client_secret": "''${client_secret}",
                "auth_uri": "https://accounts.google.com/o/oauth2/auth",
                "token_uri": "https://oauth2.googleapis.com/token"
              }
            }
            JSONEOF

            echo "Run: gog auth credentials \"$tmp/client_secret.json\""
            gog auth credentials "$tmp/client_secret.json"
          '')

          # AgentMail script runners (with API key injected)
          checkInboxRunner
          sendEmailRunner
          setupWebhookRunner

          # Morning nudge time calculator (stdlib only, no secrets needed)
          nudgeTime

          # Notion CLI — for Kestrel's Obsidian→Notion bridge
          ntn
        ];

        systemd.user.slices.ai = {
          Unit.Description = "Interactive user AI services";
          Slice = {
            CPUWeight = 100;
            IOWeight = 100;
          };
        };

        systemd.user.services.openclaw-gateway = {
          Unit = {
            Description = "OpenClaw gateway";
            # Order after agenix (decrypts the EnvironmentFile secret) without
            # Wants: it is a RemainAfterExit=no oneshot pulled in by
            # default.target, so Wants would redecrypt on every restart.
            After = [
              "network-online.target"
              "agenix.service"
            ];
            Wants = [ "network-online.target" ];
          };
          Service = {
            Slice = "ai.slice";
            MemoryHigh = "12G";
            MemoryMax = "16G";
            OOMScoreAdjust = 500;
            # NOTE: paths are spelled absolutely (not via %h) because
            # `openclaw doctor` reads the raw unit file rather than the
            # runtime-expanded environment, and treats `%h` literally —
            # which makes its service-config and PATH validations fail.
            ExecStartPre = [
              "${openclawTempCleanup}"
              "${openclawGatewayBootstrap}"
              "${openclawAudioConfigPatch}/bin/openclaw-audio-config-patch --mcp-server ${openclawMcpServer} ${openclawStateDir}/openclaw.json ${openclawWhisper}/bin/openclaw-whisper ${openclawChromium}/bin/openclaw-chromium"
            ];
            ExecStart = "${openclawBin} gateway --port 18789";
            ExecStopPost = "${openclawTempCleanup}";
            WorkingDirectory = openclawStateDir;
            Restart = "always";
            RestartSec = "5s";
            TimeoutStartSec = "30s";
            TimeoutStopSec = "330s";
            KillMode = "mixed";
            # PARALLEL_API_KEY for the websearch MCP Authorization placeholder;
            # systemd reads the agenix file, never the Nix evaluation.
            EnvironmentFile = hmConfig.age.secrets.parallel.path;
            Environment = [
              "HOME=/home/tunnel"
              "PATH=/home/tunnel/.local/bin:/home/tunnel/.nix-profile/bin:${openclawPrefix}/bin:/home/tunnel/bin:/run/current-system/sw/bin:${gatewayPath}"
              "NPM_CONFIG_PREFIX=${openclawPrefix}"
              "OPENCLAW_STATE_DIR=${openclawStateDir}"
            ];
          };
          Install.WantedBy = [ "default.target" ];
        };

        # Remote Todoist MCP endpoint (auth handled by MCP client/OAuth flow).
        mcp-servers.settings.servers.todoist = {
          type = "http";
          url = "https://ai.todoist.net/mcp";
        };

        # Home Assistant MCP server on iot (modules/iot/ha-mcp.nix). LAN-only;
        # iot's homeAddress is 192.168.8.111 (modules/hosts.nix).
        mcp-servers.settings.servers.ha-mcp = {
          type = "http";
          url = "http://192.168.8.111:8086/mcp";
        };
      };
    };
}
