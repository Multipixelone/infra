{ inputs, lib, ... }:
let
  # Route and service share one gate: the Honcho origin's secret plus the
  # dashboard's admin JWT and login file, all from the pinned secrets input.
  secretFiles = {
    pilot = "${inputs.secrets}/honcho/pilot.env.age";
    # Raw compact admin JWT (`ad: true`), signed outside this repo. Shared
    # with the future CLI by this pin path only; the signer never comes here.
    adminJwt = "${inputs.secrets}/honcho/admin.jwt.age";
    # Exactly DASHBOARD_PASSWORD and DASHBOARD_SESSION_SECRET (>= 32 chars).
    login = "${inputs.secrets}/honcho/dashboard-login.env.age";
  };
  enabled = lib.all builtins.pathExists (lib.attrValues secretFiles);
  port = 9483;
  webPort = toString port;
  honchoPort = "9482";
  honchoOrigin = "http://127.0.0.1:${honchoPort}";
  uid = 30776;
  id = toString uid;
  image = "ghcr.io/outpoints/honcho-dashboard:1.6.0@sha256:6185f2abc11088579bd362b7084c13426630deb5511578defc742ca9759bf7c3";
  node = "/usr/local/bin/node";
  inContainer = "/run/honcho-ui-launch.mjs";
in
{
  servicePublication.applications = lib.optionalAttrs enabled {
    honcho-ui = {
      site = "nyc";
      public = false;
      homepage = {
        name = "Honcho";
        group = "AI";
        description = "Honcho memory dashboard";
        icon = "mdi-brain";
      };
      routes.root = {
        backend = {
          host = "link";
          inherit port;
        };
        proxy.host = "link";
        health = {
          # Unauthenticated liveness; every data route needs the login cookie.
          path = "/api/healthz";
          expectedStatuses = [ 200 ];
          timeoutSeconds = 5;
        };
      };
    };
  };

  configurations.nixos.link.module =
    { config, pkgs, ... }:
    let
      secrets = config.age.secrets;
      launcher = ../../lib/honcho-ui-launch.mjs;
      healthCommand = lib.escapeShellArgs [
        node
        inContainer
        "health"
        webPort
      ];
      nft = lib.getExe pkgs.nftables;
      # Loopback only: Honcho's API, its own health probe, and replies to the
      # local reverse proxy. Everything else from this UID is rejected.
      egressRules = pkgs.writeText "honcho-ui-egress.nft" ''
        add table inet honcho_ui_egress
        flush table inet honcho_ui_egress
        table inet honcho_ui_egress {
          chain output {
            type filter hook output priority filter - 5; policy accept;
            meta skuid ${id} oifname "lo" ip daddr 127.0.0.1 tcp dport { ${honchoPort}, ${webPort} } accept
            meta skuid ${id} oifname "lo" ip daddr 127.0.0.1 tcp sport ${webPort} ct direction reply accept
            meta skuid ${id} counter reject
          }
        }
      '';
      required = [
        "honcho-ui-egress.service"
      ]
      ++ lib.optional config.systemd.sysusers.enable "agenix-chown.service";
    in
    lib.mkIf enabled {
      assertions = [
        {
          assertion = config.virtualisation.oci-containers.backend == "podman";
          message = "The Honcho dashboard requires Link's Podman OCI backend.";
        }
        {
          assertion = config.virtualisation.oci-containers.containers ? honcho-api;
          message = "The Honcho dashboard requires the Honcho API on Link.";
        }
      ];
      users.groups.honcho-ui.gid = uid;
      users.users.honcho-ui = {
        inherit uid;
        group = "honcho-ui";
        isSystemUser = true;
      };
      age.secrets = {
        honcho-ui-admin-jwt = {
          file = secretFiles.adminJwt;
          owner = "honcho-ui";
          group = "honcho-ui";
          mode = "0400";
        };
        honcho-ui-login = {
          file = secretFiles.login;
          owner = "honcho-ui";
          group = "honcho-ui";
          mode = "0400";
        };
      };

      virtualisation.oci-containers.containers.honcho-ui = {
        inherit image;
        # Digest-pinned; fetched once on first start, never re-pulled.
        pull = "missing";
        user = "${id}:${id}";
        entrypoint = node;
        cmd = [
          inContainer
          "run"
        ];
        # Non-secret only. The launcher refuses to start if any credential or
        # DB/log/trace/operator-write variable appears here, and injects the
        # admin token and login from the read-only mounts after parsing them.
        environment = {
          HOSTNAME = "127.0.0.1";
          PORT = webPort;
          HONCHO_PROXY_BASE_URL = honchoOrigin;
          HONCHO_PROXY_ALLOWED_BASES = honchoOrigin;
          NEXT_TELEMETRY_DISABLED = "1";
          HOME = "/tmp";
        };
        volumes = [
          "${launcher}:${inContainer}:ro"
          "${secrets.honcho-ui-admin-jwt.path}:/run/honcho-ui/admin.jwt:ro"
          "${secrets.honcho-ui-login.path}:/run/honcho-ui/login.env:ro"
        ];
        podman.sdnotify = "healthy";
        extraOptions = [
          "--cgroup-parent=ai.slice"
          "--network=host"
          "--userns=host"
          "--cap-drop=ALL"
          "--security-opt=no-new-privileges"
          "--read-only"
          "--http-proxy=false"
          "--tmpfs=/tmp:rw,noexec,nosuid,size=16m"
          "--tmpfs=/app/.next/cache:rw,noexec,nosuid,size=64m,mode=1777"
          "--health-cmd=${healthCommand}"
          "--health-interval=15s"
          "--health-timeout=6s"
          "--health-retries=3"
          "--health-start-period=10s"
          "--health-on-failure=kill"
        ];
      };

      systemd.services = {
        honcho-ui-egress = {
          description = "Honcho dashboard network egress allowlist (socket UID)";
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${nft} -f ${egressRules}";
            ExecStop = "${nft} delete table inet honcho_ui_egress";
          };
        };
        podman-honcho-ui = {
          requires = required;
          after = required ++ [ "podman-honcho-api.service" ];
          bindsTo = [ "honcho-ui-egress.service" ];
          partOf = [ "honcho-ui-egress.service" ];
          restartTriggers = [
            secretFiles.adminJwt
            secretFiles.login
          ];
          # Bounded: a failed pull or bad credential stops after three tries
          # instead of looping through a switch.
          unitConfig = {
            StartLimitIntervalSec = "15min";
            StartLimitBurst = 3;
          };
          serviceConfig = {
            Slice = "ai.slice";
            # The OCI module sets TimeoutStartSec = 0 for generated units.
            TimeoutStartSec = lib.mkForce "5min";
            RestartSec = "30s";
          };
        };
      };
    };
}
