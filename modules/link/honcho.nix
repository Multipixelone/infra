{ inputs, lib, ... }:
let
  # The same pinned-input condition governs the origin and its private route.
  secretFile = "${inputs.secrets}/honcho/pilot.env.age";
  enabled = builtins.pathExists secretFile;
  port = 9482;
  webPort = toString port;
  uid = 30775;
  id = toString uid;
  image = "ghcr.io/plastic-labs/honcho:v3.9.0@sha256:9a2720cb9d9ff5c9eea101d1ba7a6176bb249bd23c05d433b6decec185b1e9d1";
  # Client credentials: home-manager agenix (tunnel identity), never the host.
  # OpenCode gets the workspace-scoped JWT; the CLI the shared dashboard admin
  # JWT, which stays absent (CLI fails closed) until the secrets pin carries it.
  clientUrl = "https://honcho.nyc.finnrut.is";
  clientWorkspace = "personal";
  opencodeJwtFile = "${inputs.secrets}/honcho/clients/opencode.jwt.age";
  adminJwtFile = "${inputs.secrets}/honcho/admin.jwt.age";
  embeddingModel = "qwen3-embedding:4b";
  # Supervised preload only; `ollama pull` follows a mutable tag. The startup
  # and API health probes check the actual manifest digest in the local store.
  embeddingDigest = "df5bd2e3c74cd8d069d21dc038f1b359fcdc9458fce1c99bd43c9eb1518ff907";
  dimensions = "1536";
  llmModel = "Subagent";
  ollamaUrl = "http://127.0.0.1:11434/v1";
  omniRouteUrl = "http://127.0.0.1:20128/v1";
  dumpDir = "/var/backup/honcho";

  # HM module for Link and Hylia. @honcho-ai/opencode-honcho 0.3.0 resolves
  # HONCHO_API_KEY first, then HONCHO_BASE_URL/HONCHO_WORKSPACE/
  # HONCHO_PEER_NAME/HONCHO_AI_PEER over hosts.opencode. Read the workspace JWT
  # at launch into the OpenCode process (its children inherit it); never into
  # config or the shell. Fails closed without a well-formed token.
  opencodeHoncho =
    {
      openclawGateway ? false,
    }:
    hm@{ pkgs, ... }:
    let
      hasOpencodeJwt = builtins.pathExists opencodeJwtFile;
      # Keep OpenCode automation prompts out of live Honcho sync and V2 transcript imports.
      honchoPlugin =
        pkgs.runCommand "opencode-honcho-0.3.0"
          {
            src = pkgs.fetchurl {
              url = "https://registry.npmjs.org/@honcho-ai/opencode-honcho/-/opencode-honcho-0.3.0.tgz";
              hash = "sha256-Q9vBKo3rx0GpEmsma7NfvEgRgR6zLyvxP7Ic+ArapzA=";
            };
          }
          ''
            mkdir -p "$out"
            tar -xzf "$src" -C "$out" --strip-components=1
            substituteInPlace "$out/dist/server.js" \
              --replace-fail '|| metadata.schedule !== undefined);' \
              '|| metadata.schedule !== undefined || metadata.automation !== undefined);'
            substituteInPlace "$out/dist/tui.js" "$out/dist/import.js" \
              --replace-fail '      for (const message of page.data) {' \
              $'      for (const message of page.data) {\n        if (message.type === "user" && message.metadata?.automation !== undefined)\n          continue;'
          '';
      tokenPath = hm.config.age.secrets.honcho-opencode-jwt.path;
      tunnelPackage = if openclawGateway then hm.config.opencodeSystemd.package else pkgs.opencode;
      opencodeWithHoncho =
        basePackage: peer:
        pkgs.symlinkJoin {
          pname = "opencode";
          inherit (basePackage) version meta;
          passthru = basePackage.passthru or { };
          paths = [ basePackage ];
          nativeBuildInputs = [ pkgs.makeWrapper ];
          postBuild = ''
            wrapProgram $out/bin/opencode \
              --set HONCHO_BASE_URL ${clientUrl} \
              --set HONCHO_WORKSPACE ${clientWorkspace} \
              --set HONCHO_PEER_NAME ${lib.escapeShellArg peer} \
              --set HONCHO_AI_PEER opencode \
              --run ${lib.escapeShellArg ''
                # Never pass an inherited (possibly admin) key through.
                unset HONCHO_API_KEY
                honcho_jwt=
                if [ -r ${tokenPath} ]; then
                  IFS= read -r honcho_jwt < ${tokenPath} || true
                fi
                if [[ ! "$honcho_jwt" =~ ^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$ ]]; then
                  echo 'opencode: Honcho workspace token missing, unreadable, or malformed; check the agenix user service.' >&2
                  exit 1
                fi
                export HONCHO_API_KEY="$honcho_jwt"
                unset honcho_jwt''}
          '';
        };
    in
    lib.mkIf hasOpencodeJwt (
      {
        age.secrets.honcho-opencode-jwt.file = opencodeJwtFile;
        programs.opencode = {
          package = lib.mkForce (opencodeWithHoncho tunnelPackage "tunnel");
          settings.plugins = [
            "${honchoPlugin}"
            "${./honcho-repo-handoff}"
          ];
        };
      }
      // lib.optionalAttrs openclawGateway {
        # The gateway starts its own OpenCode server without changing the CLI peer.
        systemd.user.services.openclaw-gateway.Service.Environment = [
          "OPENCLAW_OPENCODE_COMMAND=${opencodeWithHoncho pkgs.opencode "agent-main"}/bin/opencode"
        ];
      }
    );
in
{
  # PostgreSQL/psql migration script; the repo has no SQL formatter.
  perSystem.treefmt.settings.global.excludes = [ "lib/honcho-embedding-identity.sql" ];

  servicePublication.applications = lib.optionalAttrs enabled {
    honcho = {
      site = "nyc";
      public = false;
      routes.root = {
        backend = {
          host = "link";
          inherit port;
        };
        proxy.host = "link";
        health = {
          path = "/health";
          expectedStatuses = [ 200 ];
          timeoutSeconds = 5;
        };
      };
    };
  };

  configurations.nixos.link.module =
    { config, pkgs, ... }:
    let
      pg = config.services.postgresql;
      pgSocket = "/run/postgresql";
      pgPort = toString pg.settings.port;
      pgArgs = "--host=${pgSocket} --port=${pgPort} --dbname=honcho";
      podman = lib.getExe config.virtualisation.podman.package;
      launcher = ../../lib/honcho-pilot.py;
      identity = ../../lib/honcho-embedding-identity.sql;
      secretPath = config.age.secrets.honcho-pilot.path;
      python = "/app/.venv/bin/python";
      inContainer = "/run/honcho-pilot.py";

      tokenizerFiles = {
        o200k_base = "446a9538cb6c348e3516120d7c08b09f57c36495e2acfffe59a5bf8b0cfb1a2d";
        cl100k_base = "223921b76ee99bde995b7ff738513eef100fb51d18c93597a113bcffe865b2a7";
      };
      tokenizers = pkgs.runCommand "honcho-tiktoken-cache" { } (
        "mkdir -p \"$out\"\n"
        + lib.concatStrings (
          lib.mapAttrsToList (
            encoding: sha256:
            let
              url = "https://openaipublic.blob.core.windows.net/encodings/${encoding}.tiktoken";
              file = pkgs.fetchurl { inherit url sha256; };
            in
            ''
              cp ${file} "$out/${builtins.hashString "sha1" url}"
            ''
          ) tokenizerFiles
        )
      );

      llm = {
        transport = "openai";
        model = llmModel;
        overrides = {
          base_url = omniRouteUrl;
          api_key_env = "HONCHO_OMNIROUTE_API_KEY";
        };
      };
      dialecticLevels = lib.genAttrs [ "minimal" "low" "medium" "high" "max" ] (_: {
        # The upstream level model's field is uppercase; its override keys
        # are lowercase. Keep each level's distinct tool and token budgets.
        MODEL_CONFIG = llm;
      });
      environment = {
        AUTH_USE_AUTH = "true";
        HONCHO_CONFIG_TOML_DISABLED = "1";
        MULTI_TENANT = "false";
        DB_CONNECTION_URI = "postgresql+psycopg://honcho@/honcho?host=${pgSocket}&port=${pgPort}";
        DB_POOL_SIZE = "4";
        DB_MAX_OVERFLOW = "2";
        DB_SQL_DEBUG = "false";
        DB_TRACING = "false";
        CACHE_ENABLED = "false";
        SENTRY_ENABLED = "false";
        TELEMETRY_ENABLED = "false";
        TELEMETRY_TRACE_PAYLOADS_ENABLED = "false";
        METRICS_ENABLED = "false";
        COLLECT_METRICS_LOCAL = "false";
        TRACE_VIEWER_ENABLED = "false";
        CORS_ORIGINS = "[]";
        DERIVER_ENABLED = "true";
        DERIVER_SCHEDULER = "deriver";
        DERIVER_WORKERS = "2";
        ORGANIZER_CONCURRENCY = "1";
        # Automatic omni dreams (deduction + induction) on the deriver scheduler:
        # a pair qualifies at 25 new explicit conclusions, fires after 15 idle
        # minutes, at most once per 2 h. Queued dreams share DERIVER_WORKERS.
        DREAM_ENABLED = "true";
        DREAM_ENABLED_TYPES = builtins.toJSON [ "omni" ];
        DREAM_DOCUMENT_THRESHOLD = "25";
        DREAM_IDLE_TIMEOUT_MINUTES = "15";
        DREAM_MIN_HOURS_BETWEEN_DREAMS = "2";
        LOG_LEVEL = "WARNING";
        DERIVER_MODEL_CONFIG = builtins.toJSON llm;
        SUMMARY_MODEL_CONFIG = builtins.toJSON llm;
        # Summarize sooner than the 20/60 defaults so short sessions get one.
        SUMMARY_MESSAGES_PER_SHORT_SUMMARY = "12";
        SUMMARY_MESSAGES_PER_LONG_SUMMARY = "30";
        DIALECTIC_LEVELS = builtins.toJSON dialecticLevels;
        ORGANIZER_MODEL_CONFIG = builtins.toJSON llm;
        DREAM_DEDUCTION_MODEL_CONFIG = builtins.toJSON llm;
        DREAM_INDUCTION_MODEL_CONFIG = builtins.toJSON llm;
        VECTOR_STORE_TYPE = "pgvector";
        EMBEDDING_VECTOR_DIMENSIONS = dimensions;
        EMBEDDING_MAX_CONCURRENT_EMBEDDINGS = "2";
        EMBEDDING_MAX_PENDING_EMBED_TASKS = "8";
        EMBEDDING_MODEL_CONFIG = builtins.toJSON {
          transport = "openai";
          model = embeddingModel;
          dimensions_mode = "always";
          encoding_format_mode = "float";
          overrides = {
            base_url = ollamaUrl;
            api_key_env = "HONCHO_OLLAMA_DUMMY_KEY";
          };
        };
        HONCHO_OLLAMA_DUMMY_KEY = "ollama-local-only";
        TIKTOKEN_CACHE_DIR = "/run/honcho-tokenizers";
        HOME = "/tmp";
      };
      volumes = [
        "${pgSocket}:${pgSocket}:ro"
        "${tokenizers}:/run/honcho-tokenizers:ro"
        "${launcher}:${inContainer}:ro"
        "${secretPath}:/run/honcho-pilot.env:ro"
      ];
      # Rootful Podman has a host-identity application UID for peer auth and
      # uid-based host egress filtering. No root inside the payload.
      extraOptions = [
        "--network=host"
        "--userns=host"
        "--cap-drop=ALL"
        "--security-opt=no-new-privileges"
        "--read-only"
        "--http-proxy=false"
      ];
      container = {
        inherit
          image
          environment
          volumes
          ;
        # Only the API and deriver payloads, not the migration container.
        extraOptions = extraOptions ++ [ "--cgroup-parent=ai.slice" ];
        user = "${id}:${id}";
        workdir = "/app";
        entrypoint = python;
        pull = "never";
        # Upstream exceptions can contain request/response/user content; using
        # only systemd's lifecycle and our fixed-message preflight diagnostics
        # is intentional during the pilot.
        log-driver = "none";
      };
      healthCommand = lib.escapeShellArgs [
        python
        inContainer
        "health"
        embeddingModel
        embeddingDigest
        webPort
      ];
      nft = lib.getExe pkgs.nftables;
      egressRules = pkgs.writeText "honcho-egress.nft" ''
        add table inet honcho_egress
        flush table inet honcho_egress
        table inet honcho_egress {
          chain output {
            type filter hook output priority filter - 5; policy accept;
            meta skuid ${id} oifname "lo" ip daddr 127.0.0.1 tcp dport { 11434, 20128, ${webPort} } accept
            meta skuid ${id} oifname "lo" ip daddr 127.0.0.1 tcp sport ${webPort} ct direction reply accept
            meta skuid ${id} counter reject
          }
        }
      '';
      psql = lib.getExe' pg.finalPackage "psql";
      runuser = lib.getExe' pkgs.util-linux "runuser";
      migrationFlags = lib.escapeShellArgs (
        extraOptions
        ++ [
          "--name=honcho-db-migrate"
          "--replace"
          "--rm"
          "--sdnotify=ignore"
          "--pull=never"
          "--log-driver=none"
          "--user=${id}:${id}"
          "--workdir=/app"
          "--entrypoint=${python}"
        ]
        ++ lib.mapAttrsToList (name: value: "--env=${name}=${value}") environment
        ++ map (volume: "--volume=${volume}") volumes
        ++ [
          image
          inContainer
          "migrate"
        ]
      );
      prepare = pkgs.writeShellScript "honcho-prepare" ''
        set -euo pipefail
        identity_guard() {
          ${runuser} -u postgres -- ${psql} -X ${pgArgs} -v ON_ERROR_STOP=1 \
            -v model=${lib.escapeShellArg embeddingModel} -v digest=${embeddingDigest} \
            -v dimensions=${dimensions} -v record="$1" -f ${identity} >/dev/null
        }
        ${lib.getExe pkgs.python3} ${launcher} ready ${
          lib.escapeShellArgs [
            embeddingModel
            embeddingDigest
            llmModel
            secretPath
          ]
        }
        identity_guard false
        ${runuser} -u postgres -- ${psql} -X ${pgArgs} -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
        BEGIN;
        REVOKE CONNECT, TEMPORARY ON DATABASE honcho FROM PUBLIC;
        CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;
        CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA public;
        CREATE EXTENSION IF NOT EXISTS btree_gin WITH SCHEMA public;
        COMMIT;
        SQL
        if ! ${podman} run ${migrationFlags}; then
          echo 'Honcho bootstrap failed; check the pinned image and migration state.' >&2
          exit 1
        fi
        identity_guard true
      '';
      pgDump = pkgs.writeShellScript "honcho-pg-dump" ''
        set -euo pipefail
        umask 077
        temp=$(${lib.getExe' pkgs.coreutils "mktemp"} ${dumpDir}/.honcho.dump.XXXXXXXX)
        trap '${lib.getExe' pkgs.coreutils "rm"} -f -- "$temp"' EXIT
        # postgres can read the protected embedding identity. It writes to an
        # fd already opened by root instead of touching the private directory.
        ${runuser} -u postgres -- ${lib.getExe' pg.finalPackage "pg_dump"} \
          --format=custom --no-password ${pgArgs} > "$temp"
        ${lib.getExe' pkgs.coreutils "mv"} -fT -- "$temp" ${dumpDir}/honcho.dump
      '';
      pgUnits = [
        "postgresql.service"
        "postgresql-setup.service"
      ];
      required =
        pgUnits
        ++ [
          "honcho-egress.service"
          "ollama.service"
        ]
        ++ lib.optional config.systemd.sysusers.enable "agenix-chown.service";
    in
    lib.mkIf enabled {
      assertions = [
        {
          assertion = config.virtualisation.oci-containers.backend == "podman";
          message = "Honcho requires Link's Podman OCI backend.";
        }
        {
          assertion = pg.package.psqlSchema == "17";
          message = "Honcho expects Link's existing PostgreSQL 17; review the database change before starting it on another major.";
        }
        {
          assertion =
            config.services.ollama.enable
            && config.services.ollama.host == "127.0.0.1"
            && config.services.ollama.port == 11434;
          message = "Honcho requires Link's local Ollama at 127.0.0.1:11434.";
        }
      ];
      users.groups.honcho.gid = uid;
      users.users.honcho = {
        inherit uid;
        group = "honcho";
        isSystemUser = true;
      };
      # Exactly AUTH_JWT_SECRET (>= 32 chars) and HONCHO_OMNIROUTE_API_KEY.
      # Bare NAME=value lines only, no shell expansion, comments, or extras.
      age.secrets.honcho-pilot = {
        file = secretFile;
        owner = "honcho";
        group = "honcho";
        mode = "0400";
      };

      services.postgresql = {
        extensions = ps: [ ps.pgvector ];
        ensureDatabases = [ "honcho" ];
        ensureUsers = [
          {
            name = "honcho";
            ensureDBOwnership = true;
          }
        ];
        # Existing local peer authentication and cluster listeners stay as-is.
      };

      virtualisation.oci-containers.containers = {
        honcho-api = container // {
          cmd = [
            inContainer
            "api"
            webPort
          ];
          podman.sdnotify = "healthy";
          extraOptions = container.extraOptions ++ [
            "--health-cmd=${healthCommand}"
            "--health-interval=8s"
            "--health-timeout=6s"
            "--health-retries=3"
            "--health-on-failure=kill"
          ];
        };
        honcho-deriver = container // {
          autoStart = false;
          dependsOn = [ "honcho-api" ];
          cmd = [
            inContainer
            "deriver"
          ];
        };
      };
      systemd.services = {
        honcho-egress = {
          description = "Honcho network egress allowlist (socket UID)";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${nft} -f ${egressRules}";
            ExecStop = "${nft} delete table inet honcho_egress";
          };
        };
        podman-honcho-api = {
          requires = required;
          after = required;
          bindsTo = [ "honcho-egress.service" ];
          partOf = [ "honcho-egress.service" ];
          # Pulls the worker in only after sdnotify=healthy; re-pulls it after
          # an API health restart. The deriver binds its lifetime to this API.
          upholds = [ "podman-honcho-deriver.service" ];
          restartTriggers = [ secretFile ];
          unitConfig.StartLimitIntervalSec = 0;
          serviceConfig = {
            Slice = "ai.slice";
            ExecStartPre = [ "${prepare}" ];
            # The OCI module sets TimeoutStartSec = 0 for generated units.
            TimeoutStartSec = lib.mkForce "8min";
            RestartSec = "20s";
          };
        };
        podman-honcho-deriver = {
          bindsTo = [ "podman-honcho-api.service" ];
          partOf = [ "podman-honcho-api.service" ];
          serviceConfig = {
            Slice = "ai.slice";
            TimeoutStartSec = lib.mkForce "30s";
            RestartSec = "15s";
          };
        };
        restic-backups-srv = {
          requires = pgUnits;
          after = pgUnits;
          unitConfig.RequiresMountsFor = [ dumpDir ];
          serviceConfig.ExecStartPre = [ "${pgDump}" ];
        };
      };
      systemd.tmpfiles.rules = [ "d ${dumpDir} 0700 root root -" ];
      infra.backup.srvPaths = [ "${dumpDir}/honcho.dump" ];

      home-manager.users.tunnel =
        hm@{ pkgs, ... }:
        let
          hasAdminJwt = builtins.pathExists adminJwtFile;
          secretPath = name: hm.config.age.secrets.${name}.path;
          py = pkgs.python3Packages;
          # Upstream wheels pinned by PyPI sha256; nixpkgs has neither package.
          honchoAi = py.buildPythonPackage rec {
            pname = "honcho_ai";
            version = "2.11.0";
            format = "wheel";
            src = pkgs.fetchurl {
              url = "https://files.pythonhosted.org/packages/d6/16/c88f61502e5b8478606976592911e2e87ef16688519dc4be1d3d2ad05081/${pname}-${version}-py3-none-any.whl";
              hash = "sha256-TyjBzz8ej5EZ5guim1Ybj0H1jkjJapVtJdJvudAZnw4=";
            };
            dependencies = with py; [
              httpx
              pydantic
              certifi
            ];
            pythonImportsCheck = [ "honcho" ];
          };
          honchoCli = py.buildPythonApplication rec {
            pname = "honcho_cli";
            version = "0.7.0";
            format = "wheel";
            src = pkgs.fetchurl {
              url = "https://files.pythonhosted.org/packages/2d/f2/68c46e4d07e938b5e20f8529491ff7e609a1b30c2377e450cc7c2bdfecd8/${pname}-${version}-py3-none-any.whl";
              hash = "sha256-gTiXNa4DoYQsFDktMck64+MsL7xLaHKB6S1KSJ923TA=";
            };
            dependencies = with py; [
              certifi
              click
              honchoAi
              httpx
              questionary
              rich
              typer
            ];
            pythonImportsCheck = [ "honcho_cli" ];
          };
          # Process-only admin credential. honcho-cli 0.7.0: HONCHO_API_KEY beats
          # any stored OAuth/apiKey; HONCHO_BASE_URL and HONCHO_WORKSPACE_ID are
          # per-run overrides. A private HONCHO_CONFIG_DIR keeps anything the CLI
          # writes out of the ~/.honcho file the agent plugins share; commands
          # that persist the key or touch other agents/local stacks are refused.
          honchoCliWrapper = pkgs.writeShellApplication {
            name = "honcho";
            text = ''
              token_file=${lib.escapeShellArg (lib.optionalString hasAdminJwt (secretPath "honcho-admin-jwt"))}
              if [ -z "$token_file" ]; then
                echo 'honcho: admin token not provisioned (honcho/admin.jwt.age is not in the pinned secrets).' >&2
                exit 1
              fi
              if [ ! -r "$token_file" ]; then
                echo "honcho: admin token unreadable at $token_file; check the agenix user service." >&2
                exit 1
              fi
              # The root callback takes only flags (--json, -V), so the first
              # non-flag argument is the command.
              for arg in "$@"; do
                case "$arg" in
                  -*) continue ;;
                  init | install | start | stop)
                    echo "honcho: '$arg' is disabled; this wrapper supplies the server and token per run." >&2
                    exit 2
                    ;;
                esac
                break
              done
              HONCHO_API_KEY=
              IFS= read -r HONCHO_API_KEY <"$token_file" || true
              if [ -z "$HONCHO_API_KEY" ]; then
                echo 'honcho: admin token file is empty.' >&2
                exit 1
              fi
              export HONCHO_API_KEY
              export HONCHO_BASE_URL=${clientUrl}
              export HONCHO_URL=${clientUrl}
              export HONCHO_WORKSPACE_ID=${clientWorkspace}
              export HONCHO_NO_UPDATE_CHECK=1
              export HONCHO_CONFIG_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/honcho-cli"
              exec ${honchoCli}/bin/honcho "$@"
            '';
          };
        in
        {
          # Workspace-token OpenCode wrapper, shared with Hylia; admin stays here.
          imports = [ (opencodeHoncho { openclawGateway = true; }) ];
          age.secrets = lib.optionalAttrs hasAdminJwt { honcho-admin-jwt.file = adminJwtFile; };
          home.packages = [ honchoCliWrapper ];
        };
    };

  # Hylia's HM agenix uses the same tunnel identity (/Users/tunnel/.ssh/agenix),
  # the workspace JWT's only recipient. Workspace token only; no admin CLI.
  configurations.darwin.hylia.module.home-manager.users.tunnel.imports = [ (opencodeHoncho { }) ];
}
