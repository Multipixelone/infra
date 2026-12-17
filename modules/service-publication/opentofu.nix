args@{
  config,
  inputs,
  lib,
  rootPath,
  ...
}:
{
  gitignore = [
    "**/.terraform/*"
    "**/.tofu/*"
    "*.tfstate"
    "*.tfstate.*"
    "crash.log"
    "crash.*.log"
    "*.tfplan"
    "*.plan"
    "*.auto.tfvars"
    "*.auto.tfvars.json"
    "override.tf"
    "override.tf.json"
    "*_override.tf"
    "*_override.tf.json"
    ".terraformrc"
    "terraform.rc"
    "backend.hcl"
  ];

  perSystem =
    {
      config,
      pkgs,
      self',
      ...
    }:
    let
      tofuRoot = "infra/service-publication";
      tofu = lib.getExe pkgs.opentofu;
      workflowPath = ".github/workflows/service-publication.yaml";
      colmenaPackage = inputs.colmena.packages.${pkgs.stdenv.hostPlatform.system}.colmena;
      choreopsTodoistSyncTool = pkgs.callPackage "${rootPath}/pkgs/choreops-todoist-sync" { };
      servicePublicationBackendConfig = pkgs.writeText "service-publication-backend.hcl" ''
        bucket       = "finntf-557459769096-us-east-1-an"
        key          = "service-publication/cloudflare.tfstate"
        region       = "us-east-1"
        encrypt      = true
        use_lockfile = true
      '';
      valueOrEmpty = value: if value == null then "" else value;
      mkServicePublicationVariables =
        name: cloudflare:
        assert lib.assertMsg (
          !cloudflare.adoptionComplete
          || (cloudflare.accountId != null && cloudflare.zoneId != null && cloudflare.tunnelName != null)
        ) "service publication: the adoption gate requires all declarative Cloudflare identifiers";
        pkgs.writeText name ''
          TF_VAR_cloudflare_account_id=${lib.escapeShellArg (valueOrEmpty cloudflare.accountId)}
          TF_VAR_cloudflare_zone_id=${lib.escapeShellArg (valueOrEmpty cloudflare.zoneId)}
          TF_VAR_tunnel_name=${lib.escapeShellArg (valueOrEmpty cloudflare.tunnelName)}
          TF_VAR_bootstrap_complete=${lib.boolToString cloudflare.adoptionComplete}
        '';
      mkServicePublicationTofuTool =
        {
          cloudflare,
          opentofu ? pkgs.opentofu,
        }:
        pkgs.callPackage "${rootPath}/pkgs/service-publication-tofu" {
          inherit opentofu;
          backendConfig = servicePublicationBackendConfig;
          variablesConfig = mkServicePublicationVariables "service-publication-variables.env" cloudflare;
        };
      servicePublicationTofuTool = mkServicePublicationTofuTool {
        cloudflare = args.config.servicePublication.cloudflare;
      };
      servicePublicationTestCloudflare = {
        accountId = "example-account-id";
        zoneId = "example-zone-id";
        tunnelName = "example-tunnel";
        adoptionComplete = false;
      };
      servicePublicationTofuTestTool = mkServicePublicationTofuTool {
        cloudflare = servicePublicationTestCloudflare;
      };
      servicePublicationFakeTofu = pkgs.writeShellApplication {
        name = "tofu";
        text = ''
          : "''${SERVICE_PUBLICATION_TEST_TOFU_LOG:?test log is required}"
          printf '%s\n' "$*" >> "$SERVICE_PUBLICATION_TEST_TOFU_LOG"
          if [[ -n ''${SERVICE_PUBLICATION_TEST_TOFU_ENV_LOG:-} ]]; then
            env | grep -E '^CLOUDFLARE_' >> "$SERVICE_PUBLICATION_TEST_TOFU_ENV_LOG" || true
          fi
          if [[ -n ''${SERVICE_PUBLICATION_TEST_TOFU_CACHE_LOG:-} && $* == *" init "* ]]; then
            printf 'TF_PLUGIN_CACHE_DIR=%s\n' "''${TF_PLUGIN_CACHE_DIR-<unset>}" \
              >> "$SERVICE_PUBLICATION_TEST_TOFU_CACHE_LOG"
            printf 'TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=%s\n' \
              "''${TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE-<unset>}" \
              >> "$SERVICE_PUBLICATION_TEST_TOFU_CACHE_LOG"
          fi
          if [[ $* == *" show -json "* ]]; then
            printf '{"resource_changes":%s}\n' "''${SERVICE_PUBLICATION_TEST_RESOURCE_CHANGES:-[]}"
          fi
        '';
      };
      servicePublicationTofuGateTestTool = mkServicePublicationTofuTool {
        cloudflare = servicePublicationTestCloudflare;
        opentofu = servicePublicationFakeTofu;
      };
      servicePublicationTofuMissingConfigTestTool = mkServicePublicationTofuTool {
        cloudflare = servicePublicationTestCloudflare // {
          accountId = null;
        };
        opentofu = servicePublicationFakeTofu;
      };
      servicePublicationTofuAdoptedTestTool = mkServicePublicationTofuTool {
        cloudflare = servicePublicationTestCloudflare // {
          adoptionComplete = true;
        };
        opentofu = servicePublicationFakeTofu;
      };
      missingAdoptedConfigEvaluation = builtins.tryEval (
        mkServicePublicationVariables "invalid-service-publication-variables.env" (
          servicePublicationTestCloudflare
          // {
            accountId = null;
            adoptionComplete = true;
          }
        )
      );
      servicePublicationSmokeTool = pkgs.callPackage "${rootPath}/pkgs/service-publication-smoke" { };
      servicePublicationValidateTool =
        pkgs.callPackage "${rootPath}/pkgs/service-publication-validate"
          { };
      servicePublicationDeployTool = pkgs.callPackage "${rootPath}/pkgs/service-publication-deploy" {
        colmena = colmenaPackage;
        privilegeCommand = "/run/wrappers/bin/sudo";
        servicePublicationSmoke = servicePublicationSmokeTool;
        servicePublicationTofu = servicePublicationTofuTool;
        servicePublicationValidate = servicePublicationValidateTool;
        stateDir = "/var/lib/service-publication";
      };
      servicePublicationDeployTestPrivilege = pkgs.writeShellApplication {
        name = "service-publication-test-privilege";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          : "''${SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG:?test privilege log is required}"
          if [[ ''${1:-} == */bin/python3 && ''${4:-} == *-service-publication-ledger-probe.py && ''${6:-} == last-successful-revision ]]; then
            printf 'probe ledger %s/%s\n' "$5" "$6" >> "$SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG"
            if [[ ''${SERVICE_PUBLICATION_TEST_DENY_REVISION_READ:-} == 1 ]]; then
              exit 1
            fi
          else
            printf '%s\n' "$*" >> "$SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG"
          fi
          exec "$@"
        '';
      };
      # Behaves like ssh for the deploy's host probe: a connection failure exits
      # 255, otherwise the remote command runs under a real shell and its exit
      # status is returned. Each host's filesystem is a directory under
      # SERVICE_PUBLICATION_TEST_REMOTE_ROOT, so an absent or unreadable
      # /etc/service-publication/revision has the exit status and output it has
      # on a real host, whatever command the deploy sends to inspect it.
      servicePublicationDeployTestSsh = pkgs.writeShellApplication {
        name = "service-publication-test-ssh";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
        ];
        text = ''
          : "''${SERVICE_PUBLICATION_TEST_SSH_LOG:?test ssh log is required}"
          : "''${SERVICE_PUBLICATION_TEST_REMOTE_ROOT:?test remote root is required}"
          printf '%s\n' "$*" >> "$SERVICE_PUBLICATION_TEST_SSH_LOG"
          if [[ ''${SERVICE_PUBLICATION_TEST_SSH_FAIL:-} == 1 ]]; then
            echo "ssh: connect to host: Connection timed out" >&2
            exit 255
          fi
          while (($# > 0)); do
            case $1 in
              -o) shift 2 ;;
              -*) shift ;;
              *) break ;;
            esac
          done
          host=$1
          shift
          remote_etc="$SERVICE_PUBLICATION_TEST_REMOTE_ROOT/$host/etc/service-publication"
          remote_command="$*"
          remote_command=''${remote_command//\/etc\/service-publication/$remote_etc}
          exec bash -c "$remote_command"
        '';
      };
      servicePublicationDeployTestCommand =
        name:
        pkgs.writeShellApplication {
          inherit name;
          runtimeInputs = [ pkgs.coreutils ];
          text = ''
            : "''${SERVICE_PUBLICATION_TEST_COMMAND_LOG:?test command log is required}"
            ${
              if name == "nom" then
                ''
                  # Preserve argument boundaries: a whole list passed as one argument
                  # is not a valid multi-host build.
                  { printf 'nom'; printf ' <%s>' "$@"; printf '\n'; } >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
                  exit "''${SERVICE_PUBLICATION_TEST_NOM_STATUS:-0}"
                ''
              else
                ''
                  printf '%s %s\n' ${lib.escapeShellArg name} "$*" >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
                ''
            }
            ${lib.optionalString (name == "colmena") ''
              if [[ ''${1:-} == build && ''${SERVICE_PUBLICATION_TEST_FAIL_COLMENA_BUILD:-} == 1 ]]; then
                echo "error: a node failed to evaluate or build" >&2
                exit 1
              fi
            ''}
            ${lib.optionalString (name == "gum") ''
              [[ -t 0 && -t 2 ]] || exit 2
              exit "''${SERVICE_PUBLICATION_TEST_GUM_STATUS:?unexpected confirmation prompt}"
            ''}
            ${lib.optionalString (name == "service-publication-smoke") ''
              if [[ ''${1:-} == lan ]]; then
                if [[ ''${SERVICE_PUBLICATION_ALLOW_UNPUBLISHED_DNS:-} == 1 ]]; then
                  echo 'LAN edge DNS: allow unpublished' >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
                else
                  echo 'LAN edge DNS: require public' >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
                fi
              fi
              : "''${SERVICE_PUBLICATION_TEST_SMOKE_COUNT:?test smoke count is required}"
              count=0
              if [[ -e $SERVICE_PUBLICATION_TEST_SMOKE_COUNT ]]; then
                count=$(<"$SERVICE_PUBLICATION_TEST_SMOKE_COUNT")
              fi
              count=$((count + 1))
              printf '%s\n' "$count" > "$SERVICE_PUBLICATION_TEST_SMOKE_COUNT"
              if [[ ''${SERVICE_PUBLICATION_TEST_FAIL_FINAL_SMOKE:-} == 1 && $count -ge 2 ]]; then
                exit 1
              fi
            ''}
          '';
        };
      # Stub the evaluator's JSON response, not the hive selection expression.
      servicePublicationDeployTestNix = pkgs.writeShellApplication {
        name = "nix";
        text = ''
          : "''${SERVICE_PUBLICATION_TEST_COMMAND_LOG:?test command log is required}"
          if [[ " $* " != *" eval "* || " $* " != *" $PWD#colmenaHive "* ||
            " $* " != *" --json "* || " $* " != *" --apply "* ]]; then
            echo "expected nix eval of this repository's colmenaHive with --json and --apply" >&2
            exit 1
          fi
          printf '%s\n' 'nix eval' >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
          case ''${SERVICE_PUBLICATION_TEST_NIX_EVAL:-supported} in
            failure) exit 1 ;;
            unsupported) printf '%s\n' '{"supported":false,"reason":"unsupported hive"}' ;;
            supported)
              printf '%s\n' '{"supported":true,"drvPaths":{"link":"/nix/store/00000000000000000000000000000000-link.drv","marin":"/nix/store/11111111111111111111111111111111-marin.drv"}}'
              ;;
            *) exit 2 ;;
          esac
        '';
      };
      servicePublicationDeployTestTool = pkgs.callPackage "${rootPath}/pkgs/service-publication-deploy" {
        colmena = servicePublicationDeployTestCommand "colmena";
        gum = servicePublicationDeployTestCommand "gum";
        nix-output-monitor = servicePublicationDeployTestCommand "nom";
        privilegeCommand = lib.getExe servicePublicationDeployTestPrivilege;
        servicePublicationSmoke = servicePublicationDeployTestCommand "service-publication-smoke";
        servicePublicationTofu = servicePublicationDeployTestCommand "service-publication-tofu";
        servicePublicationValidate = servicePublicationDeployTestCommand "service-publication-validate";
        sshCommand = lib.getExe servicePublicationDeployTestSsh;
        stateDir = ".service-publication-test-state";
      };
      # Stands in for curl's TLS readiness attempt. Each hostname has a file
      # under SERVICE_PUBLICATION_TEST_CURL_DIR listing the exit statuses of its
      # successive attempts, one per line; the last one repeats. Every attempt is
      # logged as "curl NAME ADDRESS", taken from --resolve, to the command log.
      servicePublicationDeployTestCurl = pkgs.writeShellApplication {
        name = "curl";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          : "''${SERVICE_PUBLICATION_TEST_COMMAND_LOG:?test command log is required}"
          : "''${SERVICE_PUBLICATION_TEST_CURL_DIR:?test curl script directory is required}"
          resolve=
          while (($# > 0)); do
            case $1 in
              --resolve)
                resolve=$2
                shift 2
                ;;
              *) shift ;;
            esac
          done
          name=''${resolve%%:*}
          address=''${resolve##*:}
          printf 'curl %s %s\n' "$name" "$address" >> "$SERVICE_PUBLICATION_TEST_COMMAND_LOG"
          script="$SERVICE_PUBLICATION_TEST_CURL_DIR/$name"
          if [[ ! -s $script ]]; then
            echo "fake curl: no scripted status for $name" >&2
            exit 0
          fi
          mapfile -t statuses < "$script"
          if ((''${#statuses[@]} > 1)); then
            printf '%s\n' "''${statuses[@]:1}" > "$script"
          fi
          exit "''${statuses[0]}"
        '';
      };
      servicePublicationDeployTlsTestTool =
        pkgs.callPackage "${rootPath}/pkgs/service-publication-deploy"
          {
            colmena = servicePublicationDeployTestCommand "colmena";
            curl = servicePublicationDeployTestCurl;
            privilegeCommand = lib.getExe servicePublicationDeployTestPrivilege;
            servicePublicationSmoke = servicePublicationDeployTestCommand "service-publication-smoke";
            servicePublicationTofu = servicePublicationDeployTestCommand "service-publication-tofu";
            servicePublicationValidate = servicePublicationDeployTestCommand "service-publication-validate";
            sshCommand = lib.getExe servicePublicationDeployTestSsh;
            stateDir = ".service-publication-test-state";
          };
      servicePublicationPlanOnlyTestTool =
        pkgs.callPackage "${rootPath}/pkgs/service-publication-deploy"
          {
            colmena = colmenaPackage;
            privilegeCommand = lib.getExe servicePublicationDeployTestPrivilege;
            servicePublicationSmoke = pkgs.writeShellApplication {
              name = "service-publication-smoke";
              text = ''
                echo "plan-only invoked smoke probes" >&2
                exit 1
              '';
            };
            servicePublicationTofu = pkgs.writeShellApplication {
              name = "service-publication-tofu";
              text = "exit 0";
            };
            servicePublicationValidate = pkgs.writeShellApplication {
              name = "service-publication-validate";
              text = "exit 0";
            };
            stateDir = ".service-publication-plan-only-state";
          };
    in
    {
      make-shells.default.packages = [ pkgs.opentofu ];

      packages = {
        service-publication-tofu = servicePublicationTofuTool;
        service-publication-smoke = servicePublicationSmokeTool;
        service-publication-validate = servicePublicationValidateTool;
        service-publication-deploy = servicePublicationDeployTool;
      };

      apps = {
        service-publication-tofu = {
          program = servicePublicationTofuTool;
          meta.description = "Run OpenTofu operations for service publication";
        };
        service-publication-smoke = {
          program = servicePublicationSmokeTool;
          meta.description = "Run service publication smoke probes";
        };
        service-publication-validate = {
          program = servicePublicationValidateTool;
          meta.description = "Run focused, provider-safe service publication validation";
        };
        service-publication-deploy = {
          program = servicePublicationDeployTool;
          meta.description = "Run the full service publication deploy flow";
        };
      };

      treefmt.settings.formatter.opentofu = {
        command = tofu;
        options = [ "fmt" ];
        includes = [ "${tofuRoot}/*.tf" ];
      };
      treefmt.settings.global.excludes = [
        workflowPath
        "${tofuRoot}/.terraform.lock.hcl"
      ];

      files.file.${workflowPath}.source = pkgs.writers.writeJSON "service-publication-workflow.yaml" {
        name = "Service publication";
        on = {
          pull_request.paths = [
            "infra/service-publication/**"
            "lib/service-publication.nix"
            "modules/service-publication/**"
          ];
          push.paths = [
            "infra/service-publication/**"
            "lib/service-publication.nix"
            "modules/service-publication/**"
          ];
        };
        jobs.validate = {
          runs-on = "ubuntu-latest";
          permissions.contents = "read";
          steps = [
            { uses = "actions/checkout@v4"; }
            {
              uses = "opentofu/setup-opentofu@v1";
              "with".tofu_version = "1.12.5";
            }
            {
              name = "Format and validate without a backend";
              run = ''
                tofu -chdir=infra/service-publication fmt -check -diff
                tofu -chdir=infra/service-publication init -backend=false
                tofu -chdir=infra/service-publication validate
              '';
            }
          ];
        };
      };

      checks.service-publication-tofu =
        pkgs.runCommand "service-publication-tofu-check"
          {
            nativeBuildInputs = [ pkgs.opentofu ];
            src = ../../infra/service-publication;
          }
          ''
            cp -r "$src" source
            chmod -R u+w source
            cd source
            ${tofu} fmt -check -diff
            # Provider-backed `tofu validate` runs in the generated CI workflow
            # and deployment wrapper; Nix builds are deliberately networkless.
            touch "$out"
          '';

      checks.service-publication-workflow-generated =
        pkgs.runCommand "service-publication-workflow-generated-check"
          {
            src = ../..;
            workflow = config.files.file.${workflowPath}.source;
          }
          ''
            set -euo pipefail
            cmp "$workflow" "$src/${workflowPath}"
            touch "$out"
          '';

      checks.service-publication-formatting =
        pkgs.runCommand "service-publication-formatting-check"
          {
            src = ../..;
            nativeBuildInputs = [ self'.formatter ];
          }
          ''
            set -euo pipefail
            cp -r "$src" source
            chmod -R u+w source
            cd source
            treefmt --ci \
              docs/service-publication-runbook.md \
              docs/split-dns-service-publication.md \
              infra/service-publication \
              lib/service-publication.nix \
              modules/service-publication \
              pkgs/service-publication-deploy \
              pkgs/service-publication-smoke \
              pkgs/service-publication-tofu \
              pkgs/service-publication-validate
            touch "$out"
          '';

      checks.service-publication-shell-applications =
        pkgs.linkFarm "service-publication-shell-applications-check"
          [
            {
              name = "service-publication-deploy";
              path = servicePublicationDeployTool;
            }
            {
              name = "service-publication-smoke";
              path = servicePublicationSmokeTool;
            }
            {
              name = "service-publication-tofu";
              path = servicePublicationTofuTool;
            }
            {
              name = "service-publication-validate";
              path = servicePublicationValidateTool;
            }
          ];

      checks.service-publication-plan-only =
        pkgs.runCommand "service-publication-plan-only-check"
          {
            deploy = servicePublicationPlanOnlyTestTool;
            nativeBuildInputs = [ pkgs.gitMinimal ];
          }
          ''
            set -euo pipefail
            mkdir source
            cd source
            git init --quiet
            privilege_log="$PWD/privilege.log"
            SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG="$privilege_log" \
              env -u SERVICE_PUBLICATION_BLOCKY_ADDRESS "$deploy/bin/service-publication-deploy" plan-only
            if [[ -s $privilege_log || -e .service-publication-plan-only-state ]]; then
              echo "plan-only read or mutated revision state" >&2
              exit 1
            fi
            touch "$out"
          '';

      checks.service-publication-applied-revision =
        pkgs.runCommand "service-publication-applied-revision-check"
          {
            deploy = servicePublicationDeployTestTool;
            nativeBuildInputs = [
              pkgs.gitMinimal
              pkgs.jq
              pkgs.util-linux
              servicePublicationDeployTestNix
            ];
          }
          ''
            set -euo pipefail
            # The Nix builder itself may be attached to a PTY.
            export TERM=dumb
            unset SERVICE_PUBLICATION_IGNORE_HOST_REVISION
            mkdir -p source/infra/service-publication
            cd source
            git init --quiet
            git config user.email test@example.invalid
            git config user.name "Service Publication Test"
            registry=infra/service-publication/registry.json
            printf '%s\n' ${
              lib.escapeShellArg (
                builtins.toJSON {
                  applications = { };
                  routes = { };
                  internalProbes = [ ];
                  cloudflare.tunnel = {
                    ingressHost.nyc = "link";
                    connectorHosts.nyc = [ "link" ];
                  };
                  hosts = {
                    link = {
                      managedByNixOS = true;
                      deployedByColmena = true;
                      capabilities = {
                        reverseProxy = true;
                        internalDns = true;
                        publicConnector = true;
                      };
                    };
                    marin = {
                      managedByNixOS = true;
                      deployedByColmena = true;
                      capabilities = {
                        reverseProxy = false;
                        internalDns = true;
                        publicConnector = true;
                      };
                    };
                    iot = {
                      managedByNixOS = true;
                      deployedByColmena = false;
                      capabilities = {
                        reverseProxy = false;
                        internalDns = false;
                        publicConnector = false;
                      };
                    };
                  };
                }
              )
            } > "$registry"
            git add "$registry"
            git commit --quiet -m fixture
            fixture_commit=$(git rev-parse HEAD)
            revision_file=.service-publication-test-state/last-successful-revision

            # What the generated /etc/service-publication/revision holds: the
            # registry bytes without the trailing newline the file adds.
            registry_hash() { head -c -1 "$registry" | sha256sum | cut -d' ' -f1; }
            applied=$(registry_hash)

            use_fixture_paths() {
              command_log="$PWD/commands.log"
              privilege_log="$PWD/privilege.log"
              smoke_count="$PWD/smoke-count"
              ssh_log="$PWD/ssh.log"
              remote_root="$PWD/remote"
              link_revision="$remote_root/colmena.link/etc/service-publication/revision"
              export SERVICE_PUBLICATION_TEST_COMMAND_LOG="$command_log"
              export SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG="$privilege_log"
              export SERVICE_PUBLICATION_TEST_SMOKE_COUNT="$smoke_count"
              export SERVICE_PUBLICATION_TEST_SSH_LOG="$ssh_log"
              export SERVICE_PUBLICATION_TEST_REMOTE_ROOT="$remote_root"
            }
            use_fixture_paths

            reset_logs() {
              rm -f "$command_log" "$privilege_log" "$smoke_count" "$ssh_log"
            }

            # The host has a generated revision file holding this content.
            set_host_revision() {
              local file="$remote_root/colmena.$1/etc/service-publication/revision"
              mkdir -p "$(dirname "$file")"
              printf '%s\n' "$2" > "$file"
            }

            assert_no_host_or_cloudflare_change() {
              if grep -Eq '^(colmena |nom |service-publication-tofu apply)' "$command_log" 2>/dev/null ||
                grep -Eq '^(install |tee )' "$privilege_log" 2>/dev/null; then
                echo "$1" >&2
                cat "$command_log" "$privilege_log" >&2
                exit 1
              fi
            }

            assert_applied() {
              grep -q '^colmena apply ' "$command_log"
              grep -Fqx 'service-publication-tofu apply' "$command_log"
              [[ $(<"$revision_file") == "$(git rev-parse HEAD)" ]]
            }

            run_deploy() { "$deploy/bin/service-publication-deploy" "$@"; }

            run_pty_apply() {
              TERM=xterm-256color SHELL=${lib.getExe pkgs.bash} script -qec \
                'exec "$deploy/bin/service-publication-deploy" apply' /dev/null </dev/null
            }

            export SERVICE_PUBLICATION_BOOTSTRAP=1
            run_deploy apply
            unset SERVICE_PUBLICATION_BOOTSTRAP
            if [[ $(grep -n -e 'colmena build' -e 'service-publication-tofu apply' "$command_log" |
              head -n1) != *'colmena build'* ]]; then
              echo "external state was touched before every host had been built" >&2
              exit 1
            fi

            reset_logs
            set_host_revision link "$applied"
            set_host_revision marin "$applied"
            run_deploy apply
            grep -Fq colmena.link "$ssh_log"
            grep -Fq colmena.marin "$ssh_log"
            if grep -Fq colmena.iot "$ssh_log"; then
              echo "queried a host outside the service-publication deploy set" >&2
              exit 1
            fi

            (
              git clone --quiet . ../target-ahead
              cd ../target-ahead
              git config user.email test@example.invalid
              git config user.name "Service Publication Test"
              use_fixture_paths
              mkdir -p "$(dirname "$revision_file")"
              printf '%s\n' "$fixture_commit" > "$revision_file"

              # A local nh os switch shipped an internal DNS change on Link,
              # while Marin still runs the ledger inventory.
              jq -cS '.blockyRecords["iot.hosts.example.invalid"] = "192.0.2.20"' "$registry" > target.json
              mv target.json "$registry"
              git commit --quiet -am 'add internal DNS record'
              target_hash=$(registry_hash)
              [[ $target_hash != "$applied" ]]
              set_host_revision link "$target_hash"
              set_host_revision marin "$applied"
              run_deploy apply
              grep -Fq colmena.link "$ssh_log"
              grep -Fq colmena.marin "$ssh_log"
              assert_applied

              # Preserve the ledger-to-target difference so accepting unknown
              # drift must actually advance the ledger.
              printf '%s\n' "$fixture_commit" > "$revision_file"
              unknown_hash=$(printf '%064d' 0)
              set_host_revision link "$unknown_hash"
              reset_logs
              if run_deploy apply 2> drift.log; then
                echo "non-interactive apply accepted unknown host drift" >&2
                exit 1
              fi
              grep -Fq "link runs $unknown_hash" drift.log
              assert_no_host_or_cloudflare_change "non-interactive drift refusal reached a build, apply, or ledger write"
              if grep -q '^gum ' "$command_log"; then
                echo "non-interactive drift refusal prompted" >&2
                exit 1
              fi

              reset_logs
              if SERVICE_PUBLICATION_TEST_GUM_STATUS=1 run_pty_apply; then
                echo "declining reconciliation authorized a deploy" >&2
                exit 1
              fi
              grep -Eq '^gum confirm .*--default=false( |$)' "$command_log"
              assert_no_host_or_cloudflare_change "declining reconciliation reached a build, apply, or ledger write"

              reset_logs
              SERVICE_PUBLICATION_TEST_GUM_STATUS=0 run_pty_apply
              grep -Eq '^gum confirm .*--default=false( |$)' "$command_log"
              assert_applied

              # Connector overlap leaves ingress unchanged, so no move guard
              # can mask whether the revision gate rejects this exact target.
              jq -cS '.cloudflare.tunnel.connectorHosts.nyc += ["marin"]' "$registry" > target.json
              mv target.json "$registry"
              git commit --quiet -am 'add overlap connector'
              set_host_revision link "$(registry_hash)"
              set_host_revision marin "$target_hash"
              reset_logs
              if SERVICE_PUBLICATION_TEST_GUM_STATUS=0 run_pty_apply > restricted.log; then
                echo "connector change accepted target-ahead drift without an override" >&2
                exit 1
              fi
              grep -Fq 'a connector host change' restricted.log
              if grep -q '^gum ' "$command_log"; then
                echo "connector change offered interactive drift reconciliation" >&2
                exit 1
              fi
              assert_no_host_or_cloudflare_change "restricted drift refusal reached a build, apply, or ledger write"

              reset_logs
              SERVICE_PUBLICATION_IGNORE_HOST_REVISION=1 run_deploy apply
              assert_applied
            )

            # A reachable host that predates on-host revision tracking has no
            # revision file; reading it fails like a real cat (status 1, no
            # output). That is not an unreachable host: the deploy installs
            # the file, so it must proceed rather than demand an override.
            reset_logs
            rm -f "$link_revision"
            if ! run_deploy apply 2> untracked.log; then
              echo "a reachable host without a revision file was treated as unreadable" >&2
              cat untracked.log >&2
              exit 1
            fi
            grep -Fq 'no applied revision recorded on link' untracked.log
            if grep -Fq 'could not read' untracked.log; then
              echo "a reachable host without a revision file was reported unreadable" >&2
              cat untracked.log >&2
              exit 1
            fi
            grep -Fq 'colmena apply' "$command_log"

            # A revision file that exists but cannot be read says nothing about
            # what the host runs, so it still blocks classification.
            reset_logs
            set_host_revision link "$applied"
            chmod 000 "$link_revision"
            if [[ -r $link_revision ]]; then
              echo "harness: the build user can read a mode-000 file; the unreadable case cannot be exercised" >&2
              exit 1
            fi
            if run_deploy apply 2> unreadable.log; then
              echo "apply proceeded past an unreadable applied revision" >&2
              exit 1
            fi
            grep -Fq 'could not read /etc/service-publication/revision from link' unreadable.log
            assert_no_host_or_cloudflare_change "an unreadable applied revision built or deployed something"
            chmod 644 "$link_revision"

            reset_logs
            if SERVICE_PUBLICATION_TEST_SSH_FAIL=1 SERVICE_PUBLICATION_IGNORE_HOST_REVISION=1 \
              run_deploy apply 2> unreachable.log; then
              echo "the override authorized a deploy despite an unreachable host" >&2
              exit 1
            fi
            grep -Fq 'could not read /etc/service-publication/revision from link' unreachable.log
            assert_no_host_or_cloudflare_change "an unreachable host reached a build, apply, or ledger write"

            touch "$out"
          '';

      checks.service-publication-deploy-revision-state =
        pkgs.runCommand "service-publication-deploy-revision-state-check"
          {
            deploy = servicePublicationDeployTestTool;
            nativeBuildInputs = [
              pkgs.gitMinimal
              pkgs.jq
              pkgs.util-linux
              servicePublicationDeployTestNix
            ];
          }
          ''
            set -euo pipefail
            mkdir -p source/infra/service-publication
            cd source
            git init --quiet
            git config user.email test@example.invalid
            git config user.name "Service Publication Test"
            printf '%s\n' \
              '{"applications":{},"routes":{},"internalProbes":[],"cloudflare":{"tunnel":{"ingressHost":{}}}}' \
              > infra/service-publication/registry.json
            git add infra/service-publication/registry.json
            git commit --quiet -m fixture

            state_arg=.service-publication-test-state
            state_dir="$PWD/$state_arg"
            revision_file="$state_dir/last-successful-revision"
            command_log="$PWD/commands.log"
            privilege_log="$PWD/privilege.log"
            smoke_count="$PWD/smoke-count"
            expected_revision=$(git rev-parse HEAD)
            export SERVICE_PUBLICATION_TEST_COMMAND_LOG="$command_log"
            export SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG="$privilege_log"
            export SERVICE_PUBLICATION_TEST_SMOKE_COUNT="$smoke_count"
            export TERM=dumb

            run_deploy() { "$deploy/bin/service-publication-deploy" "$@"; }

            run_pty() {
              TERM=xterm-256color SHELL=${lib.getExe pkgs.bash} script -qec "$1" /dev/null </dev/null
            }

            run_terminal_apply() {
              # Give only stderr a PTY for the build UI, not for bootstrap.
              run_pty 'exec "$deploy/bin/service-publication-deploy" apply </dev/null >terminal-apply.log'
            }

            assert_bootstrap_refused() {
              local reason=$1
              shift
              rm -f "$command_log" "$privilege_log" "$smoke_count"
              if "$@"; then
                echo "$reason unexpectedly authorized a deploy" >&2
                exit 1
              fi
              grep -Fqx "probe ledger $state_arg/last-successful-revision" "$privilege_log"
              if grep -Eq '^(colmena |nom |service-publication-tofu apply)' "$command_log" ||
                grep -Eq '^(install |tee )' "$privilege_log"; then
                echo "$reason reached a build, deployment, or ledger write" >&2
                exit 1
              fi
            }

            assert_lan_dns_phases() {
              local actual expected
              expected=$(printf '%s\n' 'LAN edge DNS: allow unpublished' \
                'service-publication-tofu apply' 'LAN edge DNS: require public')
              if ! actual=$(grep -E '^(LAN edge DNS:|service-publication-tofu apply)' "$command_log") \
                || [[ $actual != "$expected" ]]; then
                echo "only the LAN smoke before Cloudflare apply may allow unpublished DNS" >&2
                cat "$command_log" >&2
                exit 1
              fi
            }

            if SERVICE_PUBLICATION_BOOTSTRAP=1 run_deploy apply fixture/root 2> filter.log; then
              echo "a route-filtered apply unexpectedly succeeded" >&2
              exit 1
            fi
            grep -Fq 'does not accept a route filter' filter.log
            if [[ -e $state_dir ]] || grep -Eq '^(colmena |service-publication-tofu apply)' "$command_log" 2>/dev/null; then
              echo "a route-filtered apply reached a host or Cloudflare operation or touched revision state" >&2
              exit 1
            fi

            assert_bootstrap_refused 'missing state directory without authorization' run_deploy apply
            assert_bootstrap_refused 'piped yes with only stderr on a TTY' run_pty \
              'printf "yes\n" | "$deploy/bin/service-publication-deploy" apply >terminal-apply.log'
            if grep -q '^gum ' "$command_log"; then
              echo "bootstrap prompted with non-terminal stdin" >&2
              exit 1
            fi
            [[ ! -e $state_dir ]]

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            TERM=xterm-256color SERVICE_PUBLICATION_BOOTSTRAP=1 run_deploy apply 2> bootstrap.log
            [[ $(<"$revision_file") == "$expected_revision" ]]
            grep -Fqx 'colmena build --evaluator streaming --on @service-publication' "$command_log"
            if grep -Eq '^(nix eval|nom )' "$command_log"; then
              echo "a deploy with redirected stderr used the live build tree" >&2
              cat "$command_log" >&2
              exit 1
            fi
            grep -Fq "install -d -m 0750 $state_arg" "$privilege_log"
            grep -Fq "tee $state_arg/last-successful-revision" "$privilege_log"
            assert_lan_dns_phases

            # Keep the state directory but remove the ledger; this is also a
            # first run, and only a positive terminal confirmation authorizes it.
            rm "$revision_file"
            interactive_apply='exec "$deploy/bin/service-publication-deploy" apply'
            SERVICE_PUBLICATION_TEST_GUM_STATUS=1 assert_bootstrap_refused \
              'declined terminal confirmation' run_pty "$interactive_apply"
            grep -Eq '^gum confirm .*--default=false( |$)' "$command_log"
            [[ -d $state_dir && ! -e $revision_file && ! -L $revision_file ]]

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            SERVICE_PUBLICATION_TEST_GUM_STATUS=0 run_pty "$interactive_apply"
            grep -Eq '^gum confirm .*--default=false( |$)' "$command_log"
            grep -Fqx 'service-publication-tofu apply' "$command_log"
            [[ $(<"$revision_file") == "$expected_revision" ]]

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            SERVICE_PUBLICATION_ALLOW_UNPUBLISHED_DNS=1 run_deploy apply
            grep -Fqx "probe ledger $state_arg/last-successful-revision" "$privilege_log"
            [[ $(<"$revision_file") == "$expected_revision" ]]
            assert_lan_dns_phases

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            if SERVICE_PUBLICATION_TEST_FAIL_FINAL_SMOKE=1 run_deploy apply; then
              echo "apply succeeded despite a failed final smoke probe" >&2
              exit 1
            fi
            [[ $(<"$revision_file") == "$expected_revision" ]]
            if grep -Fq "tee $state_arg/last-successful-revision" "$privilege_log"; then
              echo "failed apply rewrote revision state" >&2
              exit 1
            fi

            SERVICE_PUBLICATION_TEST_DENY_REVISION_READ=1 assert_bootstrap_refused \
              'denied ledger read' run_deploy apply
            SERVICE_PUBLICATION_TEST_DENY_REVISION_READ=1 SERVICE_PUBLICATION_BOOTSTRAP=1 \
              assert_bootstrap_refused 'denied ledger read with bootstrap flag' run_deploy apply
            [[ $(<"$revision_file") == "$expected_revision" ]]

            : > "$revision_file"
            SERVICE_PUBLICATION_BOOTSTRAP=1 assert_bootstrap_refused 'empty ledger' run_deploy apply
            [[ -f $revision_file && ! -s $revision_file ]]
            printf '%s\n' 'not a commit id' > "$revision_file"
            SERVICE_PUBLICATION_BOOTSTRAP=1 assert_bootstrap_refused 'corrupt ledger' run_deploy apply
            [[ $(<"$revision_file") == 'not a commit id' ]]

            # A valid target would deploy successfully if the probe followed
            # the symlink. Refusal must leave both the link and target intact.
            mv "$revision_file" "$revision_file.target"
            printf '%s\n' "$expected_revision" > "$revision_file.target"
            ln -s "$revision_file.target" "$revision_file"
            SERVICE_PUBLICATION_BOOTSTRAP=1 assert_bootstrap_refused 'symlink ledger' run_deploy apply
            [[ $(readlink "$revision_file") == "$revision_file.target" ]]
            [[ $(<"$revision_file.target") == "$expected_revision" ]]
            rm "$revision_file"
            mv "$revision_file.target" "$revision_file"

            printf ' \n' >> infra/service-publication/registry.json
            rm -f "$command_log" "$privilege_log" "$smoke_count"
            SERVICE_PUBLICATION_ALLOW_DIRTY=1 run_deploy apply
            [[ $(<"$revision_file") == "$expected_revision" ]]
            if grep -Fq "tee $state_arg/last-successful-revision" "$privilege_log"; then
              echo "dirty emergency apply rewrote revision state" >&2
              exit 1
            fi
            git checkout --quiet -- infra/service-publication/registry.json

            # A host that fails to evaluate or build must stop the deploy before
            # anything external or on a host changes. In the withdrawal branch
            # Cloudflare goes first, so a late build failure would leave routes
            # withdrawn with hosts still serving the previous config.
            assert_nothing_applied() {
              if grep -Eq '^(colmena apply|service-publication-tofu apply)' "$command_log"; then
                echo "$1" >&2
                cat "$command_log" >&2
                exit 1
              fi
              if grep -Fq "tee $state_arg/last-successful-revision" "$privilege_log"; then
                echo "a deploy with a failed host build rewrote revision state" >&2
                exit 1
              fi
            }
            printf '%s\n' \
              '{"applications":{"app":{"canonical":"app.example.invalid"}},"routes":{"app/root":{"public":true,"proxy":{"host":"link","lanAddress":"192.0.2.10"}}},"internalProbes":[],"cloudflare":{"tunnel":{"ingressHost":{}}}}' \
              > infra/service-publication/registry.json
            git commit --quiet -am published
            published_revision=$(git rev-parse HEAD)
            git revert --quiet --no-edit HEAD
            withdrawn_revision=$(git rev-parse HEAD)
            printf '%s\n' "$published_revision" > "$revision_file"

            # An unsupported hive must use the original build barrier, unlike
            # a failed evaluation, which must stop without attempting any build.
            rm -f "$command_log" "$privilege_log" "$smoke_count"
            if SERVICE_PUBLICATION_TEST_NIX_EVAL=unsupported SERVICE_PUBLICATION_TEST_FAIL_COLMENA_BUILD=1 run_terminal_apply; then
              echo "a terminal withdrawal succeeded despite a failed fallback Colmena build" >&2
              exit 1
            fi
            grep -Fqx 'nix eval' "$command_log"
            if [[ $(grep -E '^(nom |colmena build)' "$command_log") != 'colmena build --evaluator streaming --on @service-publication' ]]; then
              echo "the unsupported hive did not fall back to the original Colmena build" >&2
              cat "$command_log" >&2
              exit 1
            fi
            assert_nothing_applied "a failed fallback Colmena build did not stop the withdrawal"
            [[ $(<"$revision_file") == "$published_revision" ]]

            assert_one_nom_build() {
              local build
              build=$(grep -E '^(nom |colmena build)' "$command_log")
              if [[ $build == *$'\n'* || $build != 'nom <build> '* || $build != *' <--no-link>'* ||
                $build != *' </nix/store/00000000000000000000000000000000-link.drv^*>'* ||
                $build != *' </nix/store/11111111111111111111111111111111-marin.drv^*>'* ]]; then
                echo "expected one nom build for both derivations and no colmena build" >&2
                cat "$command_log" >&2
                exit 1
              fi
            }

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            if SERVICE_PUBLICATION_TEST_NIX_EVAL=failure run_terminal_apply; then
              echo "a terminal withdrawal succeeded despite failed hive evaluation" >&2
              exit 1
            fi
            grep -Fqx 'nix eval' "$command_log"
            if grep -Eq '^(nom |colmena build)' "$command_log"; then
              echo "a failed hive evaluation reached a build" >&2
              cat "$command_log" >&2
              exit 1
            fi
            assert_nothing_applied "failed hive evaluation did not stop the withdrawal"
            [[ $(<"$revision_file") == "$published_revision" ]]

            rm -f "$command_log" "$privilege_log" "$smoke_count"
            if SERVICE_PUBLICATION_TEST_NOM_STATUS=1 run_terminal_apply; then
              echo "a terminal withdrawal succeeded despite a failed nom build" >&2
              exit 1
            fi
            assert_one_nom_build
            assert_nothing_applied "a failed nom build did not stop the withdrawal"
            [[ $(<"$revision_file") == "$published_revision" ]]

            # The same fixture reaches withdrawal once the prebuild succeeds:
            # complete the build before touching Cloudflare, then deploy hosts.
            rm -f "$command_log" "$privilege_log" "$smoke_count"
            run_terminal_apply
            assert_one_nom_build
            mapfile -t steps < <(grep -E '^(nom |colmena apply|service-publication-tofu apply)' "$command_log")
            if [[ ''${steps[0]:-} != 'nom <build> '* || ''${steps[1]:-} != 'service-publication-tofu apply' ||
              ''${steps[2]:-} != 'colmena apply '* ]]; then
              echo "the terminal withdrawal did not build, withdraw from Cloudflare, then deploy hosts" >&2
              cat "$command_log" >&2
              exit 1
            fi
            [[ $(<"$revision_file") == "$withdrawn_revision" ]]

            git revert --quiet --no-edit HEAD
            rm -f "$command_log" "$privilege_log" "$smoke_count"
            if SERVICE_PUBLICATION_TEST_FAIL_COLMENA_BUILD=1 run_deploy apply; then
              echo "a publication deploy succeeded although a host failed to build" >&2
              exit 1
            fi
            grep -Fq 'colmena build' "$command_log"
            assert_nothing_applied "a publication with a failed host build activated a host or applied Cloudflare"
            [[ $(<"$revision_file") == "$withdrawn_revision" ]]

            rm -rf "$state_dir"
            rm -f "$command_log" "$privilege_log" "$smoke_count"
            run_deploy plan-only
            if [[ -s $privilege_log || -e $state_dir ]]; then
              echo "plan-only read or mutated revision state" >&2
              exit 1
            fi

            touch "$out"
          '';

      checks.service-publication-tls-readiness =
        pkgs.runCommand "service-publication-tls-readiness-check"
          {
            deploy = servicePublicationDeployTlsTestTool;
            nativeBuildInputs = [ pkgs.gitMinimal ];
          }
          ''
            set -euo pipefail
            export TERM=dumb
            mkdir -p source/infra/service-publication
            cd source
            git init --quiet
            git config user.email test@example.invalid
            git config user.name "Service Publication Test"
            printf '%s\n' \
              '{"applications":{},"routes":{},"cloudflare":{"tunnel":{"ingressHost":{}}},"internalProbes":[{"hostname":"ready.example.invalid","proxyAddress":"192.0.2.10"},{"hostname":"broken.example.invalid","proxyAddress":"192.0.2.11"},{"hostname":"late.example.invalid","proxyAddress":"192.0.2.12"}]}' \
              > infra/service-publication/registry.json
            git add infra/service-publication/registry.json
            git commit --quiet -m fixture

            state_dir="$PWD/.service-publication-test-state"
            revision_file="$state_dir/last-successful-revision"
            command_log="$PWD/commands.log"
            curl_dir="$PWD/curl"
            export SERVICE_PUBLICATION_TEST_COMMAND_LOG="$command_log"
            export SERVICE_PUBLICATION_TEST_PRIVILEGE_LOG="$PWD/privilege.log"
            export SERVICE_PUBLICATION_TEST_SMOKE_COUNT="$PWD/smoke-count"
            export SERVICE_PUBLICATION_TEST_SSH_LOG="$PWD/ssh.log"
            export SERVICE_PUBLICATION_TEST_REMOTE_ROOT="$PWD/remote"
            export SERVICE_PUBLICATION_TEST_CURL_DIR="$curl_dir"
            export SERVICE_PUBLICATION_BOOTSTRAP=1

            # ready answers, broken fails for a reason other than TLS (curl 7,
            # connection refused) and late serves an unverifiable certificate
            # (curl 60) until LATE is replaced.
            reset() {
              rm -rf "$curl_dir" "$state_dir"
              rm -f "$command_log" "$SERVICE_PUBLICATION_TEST_SMOKE_COUNT"
              mkdir "$curl_dir"
              echo 0 > "$curl_dir/ready.example.invalid"
              echo 7 > "$curl_dir/broken.example.invalid"
              printf '%s\n' "$@" > "$curl_dir/late.example.invalid"
            }

            attempts() { grep -c "^curl $1 " "$command_log" || true; }

            # A certificate that never verifies must, with no wait allowed, stop
            # the deploy naming the pending target, before Cloudflare is applied
            # or a successful revision recorded.
            reset 60
            if SERVICE_PUBLICATION_TLS_READY_TIMEOUT=0 "$deploy/bin/service-publication-deploy" apply 2> timeout.log; then
              echo "apply succeeded although a certificate never verified" >&2
              exit 1
            fi
            grep -Fq 'late.example.invalid at 192.0.2.12' timeout.log
            for name in ready broken; do
              if grep -Fq "$name.example.invalid at" timeout.log; then
                echo "the TLS failure report blamed $name, which never failed TLS" >&2
                cat timeout.log >&2
                exit 1
              fi
            done
            for name in ready broken late; do
              if [[ $(attempts "$name.example.invalid") != 1 ]]; then
                echo "timeout 0 did not make exactly one attempt for $name" >&2
                cat "$command_log" >&2
                exit 1
              fi
            done
            if grep -Eq '^(service-publication-tofu apply|service-publication-smoke )' "$command_log"; then
              echo "the deploy probed or applied Cloudflare past a certificate that never verified" >&2
              cat "$command_log" >&2
              exit 1
            fi
            if [[ -e $revision_file ]]; then
              echo "a deploy stopped on TLS readiness recorded a successful revision" >&2
              exit 1
            fi

            # A certificate that verifies on its second attempt gates progress
            # until then. The ready target and the non-TLS failure (left to the
            # smoke probes) get one attempt per phase; only the TLS failure is
            # retried. The generous timeout is never reached: the retry comes
            # after one normal retry interval and succeeds.
            reset 60 0
            SERVICE_PUBLICATION_TLS_READY_TIMEOUT=30 "$deploy/bin/service-publication-deploy" apply
            # Two phases (before publication and final): one attempt each, plus
            # the single retry for late.
            for expected in ready:2 broken:2 late:3; do
              name=''${expected%%:*}
              if [[ $(attempts "$name.example.invalid") != "''${expected#*:}" ]]; then
                echo "unexpected number of TLS attempts for $name" >&2
                cat "$command_log" >&2
                exit 1
              fi
            done
            recovered=$(grep -n '^curl late.example.invalid ' "$command_log" | sed -n 2p | cut -d: -f1)
            first_smoke=$(grep -n '^service-publication-smoke ' "$command_log" | head -n1 | cut -d: -f1)
            first_apply=$(grep -n '^service-publication-tofu apply' "$command_log" | head -n1 | cut -d: -f1)
            if ((recovered > first_smoke || recovered > first_apply)); then
              echo "the deploy moved on before the certificate verified" >&2
              cat "$command_log" >&2
              exit 1
            fi
            [[ $(<"$revision_file") == "$(git rev-parse HEAD)" ]]

            touch "$out"
          '';

      checks.service-publication-move-guard =
        pkgs.runCommand "service-publication-move-guard-check"
          {
            guard = ../../pkgs/service-publication-deploy/move-guard.bash;
            nativeBuildInputs = [
              pkgs.bash
              pkgs.jq
            ];
          }
          ''
            set -euo pipefail

            previous=previous.json
            current=current.json
            printf '%s\n' \
              '{"routes":{"seerr/root":{"public":true,"proxy":{"host":"link","lanAddress":"192.168.6.6"}}},"cloudflare":{"tunnel":{"ingressHost":{"nyc":"link"}}},"hosts":{"link":{"site":"nyc","addresses":{"lan":"192.168.6.6"},"managedByNixOS":true,"capabilities":{"reverseProxy":true,"publicConnector":true}}}}' \
              > "$previous"
            printf '%s\n' \
              '{"routes":{"seerr/root":{"public":true,"proxy":{"host":"impa","lanAddress":"192.168.6.50"}}},"cloudflare":{"tunnel":{"ingressHost":{"nyc":"impa"},"connectorHosts":{"nyc":["link","impa"]}}},"hosts":{"link":{"site":"nyc","addresses":{"lan":"192.168.6.6"},"managedByNixOS":true,"capabilities":{"reverseProxy":true,"publicConnector":true}},"impa":{"site":"nyc","addresses":{"lan":"192.168.6.50"},"managedByNixOS":true,"capabilities":{"reverseProxy":true,"publicConnector":true}}}}' \
              > "$current"

            rejects() {
              label=$1
              old=$2
              new=$3
              if SERVICE_PUBLICATION_APPROVE_MOVE="''${SERVICE_PUBLICATION_APPROVE_MOVE-}" \
                bash "$guard" "$new" < "$old"; then
                echo "$label unexpectedly authorized a move" >&2
                exit 1
              fi
            }

            rejects no-token "$previous" "$current"
            SERVICE_PUBLICATION_APPROVE_MOVE=wrong-token rejects wrong-token "$previous" "$current"
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa bash "$guard" "$current" < "$previous" \
              > accepted.out 2>&1
            grep -Fq 'SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa accepted' accepted.out

            jq '.routes["seerr/root"].proxy.lanAddress = "192.168.6.51"' "$current" > altered-destination.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects altered-destination "$previous" altered-destination.json
            jq '.routes["seerr/root"].proxy.host = "not-link"' "$previous" > altered-source.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects altered-source altered-source.json "$current"
            jq '.cloudflare.tunnel.ingressHost.nyc = "not-impa"' "$current" > altered-ingress.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects altered-ingress "$previous" altered-ingress.json
            jq '.cloudflare.tunnel.connectorHosts.nyc = ["impa"]' "$current" > missing-link-connector.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects missing-link-connector "$previous" missing-link-connector.json
            jq '.cloudflare.tunnel.connectorHosts.nyc = ["link"]' "$current" > missing-impa-connector.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects missing-impa-connector "$previous" missing-impa-connector.json
            jq '.routes["another/root"] = {"public": true, "proxy": {"host": "impa", "lanAddress": "192.168.6.50"}}' "$current" > unrelated-origin.json
            SERVICE_PUBLICATION_APPROVE_MOVE=link-to-impa rejects unrelated-origin "$previous" unrelated-origin.json

            touch "$out"
          '';

      # Building writeShellApplication runs its generated-script shellcheck.
      checks.shell-applications = pkgs.linkFarm "shell-applications-check" [
        {
          name = "choreops-todoist-sync";
          path = choreopsTodoistSyncTool;
        }
        {
          name = "service-publication-deploy";
          path = servicePublicationDeployTool;
        }
        {
          name = "service-publication-smoke";
          path = servicePublicationSmokeTool;
        }
        {
          name = "service-publication-tofu";
          path = servicePublicationTofuTool;
        }
      ];

      checks.service-publication-tofu-credentials =
        pkgs.runCommand "service-publication-tofu-credentials"
          {
            src = ../..;
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
            ];
            adoptedTofu = lib.getExe servicePublicationTofuAdoptedTestTool;
            tofu = lib.getExe servicePublicationTofuTestTool;
          }
          ''
            set -euo pipefail
            cp -r "$src" source
            cd source

            tmpdir="$(mktemp -d)"
            trap 'rm -rf "$tmpdir"' EXIT

            printf '%s\n' "CLOUDFLARE_API_TOKEN=example-token" > "$tmpdir/cloudflare-api.env"
            printf '%s\n' "IGNORED=value" > "$tmpdir/cloudflare-api-missing.env"
            printf '%s\n' "CLOUDFLARE_API_TOKEN=" > "$tmpdir/cloudflare-api-empty.env"
            printf '%s\n' "AWS_SECRET_ACCESS_KEY=secret" > "$tmpdir/aws-missing.env"
            printf '%s\n' "AWS_ACCESS_KEY_ID=" > "$tmpdir/aws-empty.env"
            printf '%s\n' "AWS_SECRET_ACCESS_KEY=" >> "$tmpdir/aws-empty.env"
            printf '%s\n' \
              "AWS_ACCESS_KEY_ID=trace-access-key" \
              "AWS_SECRET_ACCESS_KEY=trace-secret-key" > "$tmpdir/aws-complete.env"

            run_case() {
              label=$1
              aws_file=$2
              capture_file="$tmpdir/credential-$label.out"

              set +e
              SERVICE_PUBLICATION_REPO_ROOT="$PWD" \
                SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/$aws_file" \
                SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare-api.env" \
                "$tofu" plan >"$capture_file" 2>&1
              status=$?
              set -e

              if [ "$status" -eq 0 ]; then
                echo "$label unexpectedly succeeded" >&2
                cat "$capture_file" >&2
                exit 1
              fi

              if ! grep -q " is unset" "$capture_file"; then
                echo "$label did not fail on a missing/empty credential variable" >&2
                cat "$capture_file" >&2
                exit 1
              fi

              if [ -e infra/service-publication/.terraform ]; then
                echo "$label reached tofu init before credential validation" >&2
                exit 1
              fi
            }

            absent_capture="$tmpdir/credential-absent.out"
            set +e
            SERVICE_PUBLICATION_REPO_ROOT="$PWD" \
              SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws-absent.env" \
              SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare-api.env" \
              "$tofu" plan >"$absent_capture" 2>&1
            absent_status=$?
            set -e
            if [ "$absent_status" -eq 0 ] || ! grep -Fq "unreadable runtime file $tmpdir/aws-absent.env" "$absent_capture"; then
              echo "absent AWS credential file did not fail at the readability gate" >&2
              cat "$absent_capture" >&2
              exit 1
            fi
            if [ -e infra/service-publication/.terraform ]; then
              echo "absent AWS credential file reached tofu init" >&2
              exit 1
            fi

            run_case missing "aws-missing.env"
            run_case empty "aws-empty.env"

            run_cloudflare_case() {
              label=$1
              cloudflare_file=$2
              capture_file="$tmpdir/cloudflare-$label.out"

              set +e
              CLOUDFLARE_API_TOKEN=ambient-token \
                SERVICE_PUBLICATION_REPO_ROOT="$PWD" \
                SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws-complete.env" \
                SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/$cloudflare_file" \
                "$tofu" plan >"$capture_file" 2>&1
              status=$?
              set -e

              if [ "$status" -eq 0 ] || ! grep -Fq "CLOUDFLARE_API_TOKEN is unset" "$capture_file"; then
                echo "$label Cloudflare credential unexpectedly passed validation" >&2
                cat "$capture_file" >&2
                exit 1
              fi
              if [ -e infra/service-publication/.terraform ]; then
                echo "$label Cloudflare credential reached tofu init" >&2
                exit 1
              fi
            }

            run_cloudflare_case missing "cloudflare-api-missing.env"
            run_cloudflare_case empty "cloudflare-api-empty.env"

            # Even an explicitly traced invocation must stop tracing before it
            # sources any runtime secret. The declarative adoption gate remains
            # false, so this proof also stops before initialization or network access.
            trace_capture="$tmpdir/credential-trace.out"
            set +e
            SERVICE_PUBLICATION_REPO_ROOT="$PWD" \
              SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws-complete.env" \
              SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare-api.env" \
              bash -x "$tofu" plan >"$trace_capture" 2>&1
            trace_status=$?
            set -e

            if [ "$trace_status" -eq 0 ] || ! grep -q "adoption gate is not complete" "$trace_capture"; then
              echo "traced credential test did not fail at the pre-init adoption gate" >&2
              exit 1
            fi
            if [ -e infra/service-publication/.terraform ]; then
              echo "traced credential test reached tofu init" >&2
              exit 1
            fi
            for secret_value in trace-access-key trace-secret-key example-token; do
              if grep -Fq "$secret_value" "$trace_capture"; then
                echo "traced credential test exposed a runtime secret" >&2
                exit 1
              fi
            done

            # The provider reads a whole family of Cloudflare variables, so none of
            # them may survive from the operator's ambient environment.
            ambient_env_log="$tmpdir/cloudflare-ambient-env.log"
            CLOUDFLARE_ACCOUNT_ID=ambient-account \
              CLOUDFLARE_API_KEY=ambient-global-key \
              CLOUDFLARE_API_TOKEN=ambient-token \
              CLOUDFLARE_API_USER_SERVICE_KEY=ambient-service-key \
              CLOUDFLARE_BASE_URL=https://ambient.example.net \
              CLOUDFLARE_EMAIL=ambient@example.net \
              CLOUDFLARE_USER_AGENT_OPERATOR_SUFFIX=ambient-suffix \
              SERVICE_PUBLICATION_REPO_ROOT="$PWD" \
              SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws-complete.env" \
              SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare-api.env" \
              SERVICE_PUBLICATION_TEST_TOFU_LOG="$tmpdir/ambient-tofu.log" \
              SERVICE_PUBLICATION_TEST_TOFU_ENV_LOG="$ambient_env_log" \
              "$adoptedTofu" plan > "$tmpdir/cloudflare-ambient.out" 2>&1
            if grep -Eq '^CLOUDFLARE_(ACCOUNT_ID|API_KEY|API_USER_SERVICE_KEY|BASE_URL|EMAIL|USER_AGENT_OPERATOR_SUFFIX)=' \
              "$ambient_env_log"; then
              echo "ambient Cloudflare provider variables survived into the OpenTofu environment" >&2
              cat "$ambient_env_log" >&2
              exit 1
            fi
            if ! grep -Fxq 'CLOUDFLARE_API_TOKEN=example-token' "$ambient_env_log"; then
              echo "the reviewed Cloudflare token did not reach the OpenTofu environment" >&2
              cat "$ambient_env_log" >&2
              exit 1
            fi

            if grep -Eq 'SERVICE_PUBLICATION_TUNNEL_SECRET_FILE|TF_VAR_tunnel_secret|service-publication-tunnel-secret' "$tofu"; then
              echo "service-publication-tofu still depends on an unnecessary Tunnel secret" >&2
              exit 1
            fi

            touch "$out"
          '';

      checks.service-publication-tofu-declarative-config =
        assert !missingAdoptedConfigEvaluation.success;
        pkgs.runCommand "service-publication-tofu-declarative-config"
          {
            gateTofu = lib.getExe servicePublicationTofuGateTestTool;
            adoptedTofu = lib.getExe servicePublicationTofuAdoptedTestTool;
            missingConfigTofu = lib.getExe servicePublicationTofuMissingConfigTestTool;
            tofu = lib.getExe servicePublicationTofuTool;
          }
          ''
            set -euo pipefail

            tmpdir="$(mktemp -d)"
            trap 'rm -rf "$tmpdir"' EXIT
            printf '%s\n' \
              "AWS_ACCESS_KEY_ID=example-access-key" \
              "AWS_SECRET_ACCESS_KEY=example-secret-key" > "$tmpdir/aws.env"
            printf '%s\n' "CLOUDFLARE_API_TOKEN=example-token" > "$tmpdir/cloudflare.env"

            run_wrapper() {
              wrapper=$1
              shift
              SERVICE_PUBLICATION_REPO_ROOT="$tmpdir" \
                SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws.env" \
                SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare.env" \
                SERVICE_PUBLICATION_TEST_TOFU_LOG="$tmpdir/tofu.log" \
                "$wrapper" "$@"
            }

            # The provider plugin cache. Every path is fixture-local and outside
            # the fixture repository; no operator cache is ever named. An ambient
            # TF_PLUGIN_CACHE_DIR stands for a cache shared with other projects.
            cache_root="$(mktemp -d)"
            trap 'rm -rf "$tmpdir" "$cache_root"' EXIT
            cache_log="$tmpdir/cache.log"
            run_cached() {
              rm -f "$tmpdir/tofu.log" "$cache_log"
              HOME="$cache_root/home" \
                XDG_CACHE_HOME="$cache_root/xdg" \
                TF_PLUGIN_CACHE_DIR="$cache_root/shared" \
                TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=1 \
                SERVICE_PUBLICATION_TEST_TOFU_CACHE_LOG="$cache_log" \
                run_wrapper "$gateTofu" adoption-plan "$@"
            }
            private_cache="$cache_root/xdg/service-publication/tofu-plugins"

            run_cached
            if ! grep -Fxq "TF_PLUGIN_CACHE_DIR=$private_cache" "$cache_log" \
              || ! grep -Fxq 'TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE=<unset>' "$cache_log"; then
              echo "init did not get exactly the private plugin cache under XDG_CACHE_HOME" >&2
              cat "$cache_log" >&2
              exit 1
            fi
            if [[ $(stat -c %a "$private_cache") != 700 || -e $cache_root/shared ]]; then
              echo "the private plugin cache is not mode 0700, or the shared cache was used" >&2
              exit 1
            fi
            # The cache must not be able to change which provider checksums are
            # trusted, and the packaged backend must still be reconfigured.
            if ! grep -Eq '(^| )init -reconfigure -backend-config=[^ ]+ -lockfile=readonly$' "$tmpdir/tofu.log"; then
              echo "init no longer reconfigures the packaged backend with a read-only lock file" >&2
              cat "$tmpdir/tofu.log" >&2
              exit 1
            fi

            # A default cache that is not private is skipped, never exposed.
            chmod 0775 "$private_cache"
            run_cached 2> "$tmpdir/unsafe-default.err"
            grep -Fq 'continuing without a provider plugin cache' "$tmpdir/unsafe-default.err"
            if ! grep -Fxq 'TF_PLUGIN_CACHE_DIR=<unset>' "$cache_log"; then
              echo "a group-writable default plugin cache reached init" >&2
              cat "$cache_log" >&2
              exit 1
            fi

            # An explicitly named cache that is not private is refused before
            # OpenTofu runs at all.
            set +e
            SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR="$private_cache" \
              run_cached > "$tmpdir/unsafe-explicit.out" 2>&1
            unsafe_explicit_status=$?
            set -e
            if [ "$unsafe_explicit_status" -eq 0 ] \
              || ! grep -Fq "refusing SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR=$private_cache" "$tmpdir/unsafe-explicit.out"; then
              echo "a group-writable explicit plugin cache was not refused" >&2
              cat "$tmpdir/unsafe-explicit.out" >&2
              exit 1
            fi
            if [ -e "$tmpdir/tofu.log" ]; then
              echo "a refused explicit plugin cache still reached OpenTofu" >&2
              exit 1
            fi

            for action in plan apply output; do
              rm -f "$tmpdir/tofu.log"
              set +e
              run_wrapper "$gateTofu" "$action" > "$tmpdir/$action.out" 2>&1
              status=$?
              set -e
              if [ "$status" -eq 0 ] || ! grep -Fq "adoption gate is not complete" "$tmpdir/$action.out"; then
                echo "$action did not fail at the declarative adoption gate" >&2
                cat "$tmpdir/$action.out" >&2
                exit 1
              fi
              if [ -e "$tmpdir/tofu.log" ]; then
                echo "$action reached tofu init before the adoption gate" >&2
                exit 1
              fi
            done

            rm -f "$tmpdir/tofu.log"
            run_wrapper "$gateTofu" adoption-plan
            grep -Fq 'init -reconfigure -backend-config=' "$tmpdir/tofu.log"
            grep -Eq 'plan -lock=true -var=bootstrap_complete=true -out=' "$tmpdir/tofu.log"
            grep -Fq 'show -json ' "$tmpdir/tofu.log"
            if grep -Fq ' apply ' "$tmpdir/tofu.log"; then
              echo "adoption-plan reached apply" >&2
              exit 1
            fi

            rm -f "$tmpdir/tofu.log"
            set +e
            SERVICE_PUBLICATION_TEST_RESOURCE_CHANGES='[{"change":{"actions":["delete","create"]}}]' \
              run_wrapper "$gateTofu" adoption-plan > "$tmpdir/adoption-replacement.out" 2>&1
            adoption_replacement_status=$?
            set -e
            if [ "$adoption_replacement_status" -eq 0 ] \
              || ! grep -Fq 'refusing 1 resource replacement' "$tmpdir/adoption-replacement.out"; then
              echo "adoption-plan did not reject a replacement" >&2
              cat "$tmpdir/adoption-replacement.out" >&2
              exit 1
            fi
            if grep -Fq ' apply ' "$tmpdir/tofu.log"; then
              echo "replacement-bearing adoption-plan reached apply" >&2
              exit 1
            fi

            rm -f "$tmpdir/tofu.log"
            set +e
            run_wrapper "$missingConfigTofu" import 'cloudflare_zero_trust_tunnel_cloudflared.managed' \
              > "$tmpdir/missing.out" 2>&1
            missing_status=$?
            set -e
            if [ "$missing_status" -eq 0 ] \
              || ! grep -Fq "declarative Nix option servicePublication.cloudflare.accountId is unset" "$tmpdir/missing.out"; then
              echo "missing declarative account ID did not fail closed" >&2
              cat "$tmpdir/missing.out" >&2
              exit 1
            fi
            if [ -e "$tmpdir/tofu.log" ]; then
              echo "missing declarative configuration reached tofu init" >&2
              exit 1
            fi

            for resource in \
              cloudflare_zero_trust_tunnel_cloudflared.managed \
              cloudflare_zero_trust_tunnel_cloudflared_config.managed; do
              set +e
              SERVICE_PUBLICATION_IMPORT_ID=wrong-account/example-tunnel-id \
                run_wrapper "$gateTofu" import "$resource" \
                > "$tmpdir/tunnel-import-shape.out" 2>&1
              tunnel_import_shape_status=$?
              set -e
              if [ "$tunnel_import_shape_status" -eq 0 ] \
                || ! grep -Fq "must be <account_id>/<tunnel_id>" "$tmpdir/tunnel-import-shape.out"; then
                echo "$resource accepted an import ID outside <account_id>/<tunnel_id>" >&2
                cat "$tmpdir/tunnel-import-shape.out" >&2
                exit 1
              fi

              SERVICE_PUBLICATION_IMPORT_ID=example-account-id/example-tunnel-id \
                run_wrapper "$gateTofu" import "$resource"
              grep -Fq 'init -reconfigure -backend-config=' "$tmpdir/tofu.log"
              grep -Fq "import -lock=true -var=bootstrap_complete=true $resource example-account-id/example-tunnel-id" "$tmpdir/tofu.log"
            done

            rm -f "$tmpdir/tofu.log"
            run_wrapper "$adoptedTofu" plan
            grep -Eq 'plan -lock=true -out=' "$tmpdir/tofu.log"
            run_wrapper "$adoptedTofu" output
            grep -Eq -- '-chdir=.*/infra/service-publication output$' "$tmpdir/tofu.log"
            SERVICE_PUBLICATION_APPROVE=APPLY run_wrapper "$adoptedTofu" apply
            grep -Eq 'apply -lock=true .+\.tfplan$' "$tmpdir/tofu.log"

            rm -f "$tmpdir/tofu.log"
            set +e
            run_wrapper "$adoptedTofu" adoption-plan > "$tmpdir/adopted-adoption-plan.out" 2>&1
            adopted_adoption_plan_status=$?
            set -e
            if [ "$adopted_adoption_plan_status" -eq 0 ] \
              || ! grep -Fq 'adoption is complete; use the normal plan command' "$tmpdir/adopted-adoption-plan.out"; then
              echo "adoption-plan remained available after adoption" >&2
              cat "$tmpdir/adopted-adoption-plan.out" >&2
              exit 1
            fi
            if [ -e "$tmpdir/tofu.log" ]; then
              echo "post-adoption adoption-plan reached tofu init" >&2
              exit 1
            fi

            if grep -Fq '/run/agenix/service-publication-bootstrap' "$tofu"; then
              echo "service-publication-tofu still depends on the obsolete agenix bootstrap file" >&2
              exit 1
            fi
            if grep -Fq 'SERVICE_PUBLICATION_BOOTSTRAP_ENV' "$tofu"; then
              echo "service-publication-tofu still accepts an out-of-band bootstrap override" >&2
              exit 1
            fi

            touch "$out"
          '';

      checks.service-publication-tunnel-ingress-guard =
        pkgs.runCommand "service-publication-tunnel-ingress-guard"
          {
            adoptedTofu = lib.getExe servicePublicationTofuAdoptedTestTool;
          }
          ''
            set -euo pipefail

            tmpdir="$(mktemp -d)"
            trap 'rm -rf "$tmpdir"' EXIT
            printf '%s\n' \
              "AWS_ACCESS_KEY_ID=example-access-key" \
              "AWS_SECRET_ACCESS_KEY=example-secret-key" > "$tmpdir/aws.env"
            printf '%s\n' "CLOUDFLARE_API_TOKEN=example-token" > "$tmpdir/cloudflare.env"

            # One adopted hostname disappears from the Tunnel ingress while another survives.
            dropping_plan='[{"type":"cloudflare_zero_trust_tunnel_cloudflared_config","change":{"actions":["update"],"before":{"config":{"ingress":[{"hostname":"adopted.example.net","service":"http://localhost:5030"},{"hostname":"kept.example.net","service":"http://localhost:5800"},{"service":"http_status:404"}]}},"after":{"config":{"ingress":[{"hostname":"kept.example.net","service":"http://localhost:5800"},{"service":"http_status:404"}]}}}}]'

            run_wrapper() {
              SERVICE_PUBLICATION_REPO_ROOT="$tmpdir" \
                SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV="$tmpdir/aws.env" \
                SERVICE_PUBLICATION_CLOUDFLARE_API_ENV="$tmpdir/cloudflare.env" \
                SERVICE_PUBLICATION_TEST_TOFU_LOG="$tmpdir/tofu.log" \
                SERVICE_PUBLICATION_TEST_RESOURCE_CHANGES="$dropping_plan" \
                "$adoptedTofu" "$@"
            }

            rm -f "$tmpdir/tofu.log"
            set +e
            SERVICE_PUBLICATION_APPROVE=APPLY \
              run_wrapper apply > "$tmpdir/unreviewed-apply.out" 2>&1
            unreviewed_apply_status=$?
            set -e
            if [ "$unreviewed_apply_status" -eq 0 ] \
              || ! grep -Fq 'adopted.example.net' "$tmpdir/unreviewed-apply.out" \
              || ! grep -Fq 'refusing to silently unpublish those hostnames' "$tmpdir/unreviewed-apply.out"; then
              echo "apply did not refuse an unreviewed Tunnel ingress removal" >&2
              cat "$tmpdir/unreviewed-apply.out" >&2
              exit 1
            fi
            if grep -Fq 'kept.example.net' "$tmpdir/unreviewed-apply.out"; then
              echo "the ingress guard reported a hostname the plan keeps" >&2
              cat "$tmpdir/unreviewed-apply.out" >&2
              exit 1
            fi
            if grep -Fq ' apply ' "$tmpdir/tofu.log"; then
              echo "an unreviewed Tunnel ingress removal reached apply" >&2
              exit 1
            fi

            rm -f "$tmpdir/tofu.log"
            run_wrapper plan > "$tmpdir/plan.out" 2>&1
            if ! grep -Fq 'WARNING: applying this plan would unpublish those hostnames' "$tmpdir/plan.out" \
              || ! grep -Fq 'adopted.example.net' "$tmpdir/plan.out"; then
              echo "plan did not warn about the Tunnel ingress removal" >&2
              cat "$tmpdir/plan.out" >&2
              exit 1
            fi

            rm -f "$tmpdir/tofu.log"
            SERVICE_PUBLICATION_APPROVE=APPLY \
              SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS='adopted.example.net,other.example.net' \
              run_wrapper apply > "$tmpdir/reviewed-apply.out" 2>&1
            grep -Eq 'apply -lock=true .+\.tfplan$' "$tmpdir/tofu.log"

            touch "$out"
          '';

      checks.service-publication-tunnel-adoption =
        pkgs.runCommand "service-publication-tunnel-adoption"
          {
            src = ../..;
            nativeBuildInputs = [ pkgs.ripgrep ];
          }
          ''
            set -euo pipefail
            cp -r "$src" source

            main=source/infra/service-publication/main.tf
            wrapper=source/pkgs/service-publication-tofu/default.nix

            rg -F 'resource "cloudflare_zero_trust_tunnel_cloudflared" "managed"' "$main"
            rg -F 'config_src = "cloudflare"' "$main"
            rg -F 'prevent_destroy = true' "$main"
            rg -F 'replacement_count' "$wrapper"
            rg -F 'Tunnel and Tunnel configuration import IDs must be <account_id>/<tunnel_id>' "$wrapper"
            rg -F '`<account_id>/<tunnel_id>` pair' source/docs/service-publication-runbook.md
            rg -F 'there is no separate configuration import ID.' source/docs/service-publication-runbook.md

            if rg -n 'tunnel_secret|service-publication-tunnel-secret|SERVICE_PUBLICATION_TUNNEL_SECRET_FILE' \
              source/infra/service-publication \
              source/modules/service-publication/runtime.nix \
              source/pkgs/service-publication-tofu; then
              echo "remotely managed Tunnel adoption still requires a locally managed Tunnel secret" >&2
              exit 1
            fi

            touch "$out"
          '';

      checks.service-publication-tofu-backend =
        pkgs.runCommand "service-publication-tofu-backend"
          {
            backendConfig = servicePublicationBackendConfig;
            tofu = lib.getExe servicePublicationTofuTool;
          }
          ''
            set -euo pipefail

            grep -Eq '^[[:space:]]*use_lockfile[[:space:]]*=[[:space:]]*true([[:space:]]|$)' "$backendConfig"
            if ! grep -Fq "backend_file=$backendConfig" "$tofu"; then
              echo "service-publication-tofu does not use the packaged backend config" >&2
              exit 1
            fi
            if ! grep -Fq 'init -reconfigure -backend-config="$backend_file"' "$tofu"; then
              echo "service-publication-tofu does not pass the packaged config to tofu init" >&2
              exit 1
            fi
            if grep -Fq '/run/agenix/service-publication-backend' "$tofu"; then
              echo "service-publication-tofu still requires the obsolete agenix backend file" >&2
              exit 1
            fi
            if grep -Fq 'SERVICE_PUBLICATION_BACKEND_FILE' "$tofu"; then
              echo "service-publication-tofu still accepts an out-of-band backend source" >&2
              exit 1
            fi

            touch "$out"
          '';

      checks.service-publication-validation = pkgs.linkFarm "service-publication-validation-check" (
        map
          (name: {
            inherit name;
            path = self'.checks.${name};
          })
          [
            "service-publication-registry"
            "service-publication-registry-generated"
            "service-publication-workflow-generated"
            "service-publication-formatting"
            "service-publication-tofu"
            "service-publication-shell-applications"
            "service-publication-plan-only"
            "service-publication-applied-revision"
            "service-publication-deploy-revision-state"
            "service-publication-tls-readiness"
            "service-publication-move-guard"
            "service-publication-operator-credentials"
            "service-publication-tofu-credentials"
            "service-publication-tofu-declarative-config"
            "service-publication-tunnel-ingress-guard"
            "service-publication-tunnel-adoption"
            "service-publication-tofu-backend"
          ]
      );

      checks.no-raw-shell-scripts =
        pkgs.runCommand "no-raw-shell-scripts"
          {
            # A path literal inside the Git flake is VCS-filtered, so this source
            # contains tracked repository files and excludes untracked files.
            src = ../..;
            nativeBuildInputs = [ pkgs.findutils ];
          }
          ''
            set -euo pipefail
            # The Tack pin bootstrapper must run even without a usable infra lock.
            raw_scripts=$(find "$src" -type f -name '*.sh' ! -path "$src/lib/update-pins.sh" -print)
            if [ -n "$raw_scripts" ]; then
              echo "tracked raw shell scripts are forbidden:" >&2
              echo "$raw_scripts" >&2
              exit 1
            fi
            touch "$out"
          '';
    };

  # A public resource can never be emitted without the same artifact carrying
  # its stable Access dependency. The pure resolver also asserts this before
  # this OpenTofu tree is generated.
  flake.servicePublicationTofuSchema =
    config.flake.servicePublicationInventory.metadata.schemaVersion;
}
