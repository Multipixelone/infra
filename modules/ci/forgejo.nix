{ config, lib, ... }:
let
  ci = import ../../lib/ci.nix { inherit lib; };
  inherit (ci) ids nixArgs;
  inherit (config.flake.meta) owner repo;

  buildFilePath = ".forgejo/workflows/build.yaml";
  updateLockFilePath = ".forgejo/workflows/update-lock.yaml";

  # The forge this repo is authoritative on. Also spelled out in
  # modules/impa/forgejo.nix (the instance) and modules/link/forgejo-runner.nix
  # (the runner's forge URL); those are NixOS modules, where `config` is a host
  # rather than the flake, so there is no shared attribute to inherit from
  # without threading flake.meta through specialArgs.
  forge = {
    domain = "git.finnrut.is";
    # The forge account, which is not the GitHub account in repo.owner.
    owner = owner.username;
    inherit (repo) name;
  };

  # The label the runner registers is `nix:host` (modules/link/forgejo-runner.nix);
  # the `:host` suffix selects native execution and `runs-on` names only the
  # label itself. There is no ubuntu-latest here, and deliberately no alias for
  # one — a GitHub-shaped label would invite copy-pasted workflows that assume a
  # container and an Ubuntu filesystem.
  runner = {
    name = "nix";
    system = "x86_64-linux";
  };

  steps = {
    # Fully qualified on purpose. A bare `actions/checkout@v4` is resolved
    # against the instance's DEFAULT_ACTIONS_URL, so pinning the host keeps the
    # workflow working regardless of how that is configured server-side.
    # data.forgejo.org mirrors checkout; it does not mirror the two GitHub
    # actions below, which is why those carry a github.com URL.
    checkout = {
      uses = "https://data.forgejo.org/actions/checkout@v4";
      "with".submodules = true;
    };

    # inputs.secrets is git+ssh://git@github.com/Multipixelone/nix-secrets.git
    # and is needed at eval time, so every `nix eval .#checks` fails without a
    # key that can read it. Same deploy key the GitHub workflows use.
    #
    # Done in-shell rather than with webfactory/ssh-agent, which is what the
    # GitHub workflows use. On a host runner that action is a poor fit: it
    # writes to ~/.ssh, and this runner's HOME is a single directory shared by
    # every job, so two concurrent jobs (capacity = 2) race on the same
    # known_hosts. Writing to a per-job temp directory and exporting
    # GIT_SSH_COMMAND has no shared state, leaves no agent process behind, and
    # drops a github.com fetch that data.forgejo.org does not mirror.
    #
    # GIT_SSH_COMMAND rather than an agent socket because Nix's git fetcher
    # spawns git with a sanitized HOME; an explicit -i path is unaffected by
    # that, and $GITHUB_ENV carries it to every later step in the job.
    installSshKey = {
      name = "Install SSH key";
      env.SSH_PRIVATE_KEY = "\${{ secrets.SSH_PRIVATE_KEY }}";
      run = ''
        set -euo pipefail

        dir="$(mktemp -d)"
        chmod 700 "$dir"
        # printf, not echo: the key must end in a newline or ssh rejects it as
        # malformed, and a secret that already ends in one is unharmed by the
        # extra blank line.
        printf '%s\n' "$SSH_PRIVATE_KEY" > "$dir/id"
        chmod 600 "$dir/id"

        # Same trust-on-first-use as the action this replaces.
        ssh-keyscan github.com > "$dir/known_hosts" 2>/dev/null

        echo "GIT_SSH_COMMAND=ssh -i $dir/id -o IdentitiesOnly=yes -o UserKnownHostsFile=$dir/known_hosts" >> "$GITHUB_ENV"
      '';
    };

    # link's system nix.conf carries `!include /run/agenix/nix`, which holds the
    # GitHub access token — but that file is 440 tunnel:users and the runner's
    # DynamicUser is in neither, so the include is unavailable to its nix
    # client. Without this the private prem-tweet input
    # (git+https://github.com/Multipixelone/prem-tweet.git) 404s and link's own
    # toplevel cannot build.
    #
    # Only the GIT_CONFIG_* form is used here, not `git config --global`: Nix's
    # git fetcher spawns git with a sanitized HOME, so a --global rewrite is
    # invisible to it. $GITHUB_OUTPUT's sibling $GITHUB_ENV exports these to
    # every later step in the job.
    githubTokenRewrite = {
      name = "Authenticate private GitHub inputs";
      run = ''
        {
          echo "GIT_CONFIG_COUNT=1"
          echo "GIT_CONFIG_KEY_0=url.https://x-access-token:''${{ secrets.GH_TOKEN_FOR_UPDATES }}@github.com/.insteadOf"
          echo "GIT_CONFIG_VALUE_0=https://github.com/"
        } >> "$GITHUB_ENV"

        # Appended, not assigned: the runner unit already exports NIX_CONFIG
        # with max-jobs and cores, and a plain NIX_CONFIG= here would silently
        # drop those and let CI build at full width. Heredoc form because the
        # value is multi-line.
        {
          echo "NIX_CONFIG<<__NIX_CONFIG_EOF__"
          printf '%s\n' "''${NIX_CONFIG:-}"
          echo "access-tokens = github.com=''${{ secrets.GH_TOKEN_FOR_UPDATES }}"
          echo "__NIX_CONFIG_EOF__"
        } >> "$GITHUB_ENV"
      '';
    };

  };

  # Every job in every workflow here needs the same three things before it can
  # evaluate the flake at all: a worktree, a key for the private `git+ssh`
  # secrets input, and a token for the private `git+https` inputs.
  sharedPreSteps = [
    steps.checkout
    steps.installSshKey
    steps.githubTokenRewrite
  ];

  checkPins = {
    name = "Check generated Tack pins";
    run = "bash lib/update-pins.sh --check";
  };

  # One invocation for the whole check set, so the ~50 s of scaffolding a
  # matrix cell used to pay — checkout, key material, fetching
  # nix-fast-build and evaluating the entire flake to resolve ONE attribute —
  # is paid once instead of 86 times.
  #
  # One eval worker at 12 GiB: individual attributes exceeded the previous
  # 3 GiB worker budget even when evaluated alone, so more workers cannot help.
  # The aggregate evaluator budget is 1×12288 MiB = 12 GiB, leaving 8 GiB below
  # batch-ci.slice's MemoryMax=20G for the runner and other CI processes.
  # MemoryHigh=14G remains the soft reclaim/throttling threshold, not spare
  # capacity; the worker budget is not a hard cap on total slice usage.
  #
  # `-j 2` multiplies with the runner unit's own `NIX_CONFIG = max-jobs = 4`
  # (modules/link/forgejo-runner.nix), so up to eight derivations build at once.
  fastBuild = ci.mkNixFastBuild {
    flakeSystem = runner.system;
    jobs = 2;
    evalWorkers = 1;
    evalMaxMemory = 12288;
    streamJsonLines = true;
    # Resolved inside the job: the dispatch-only set depends on the event.
    select = "\"$CI_SELECT\"";
  };

  updateBranch = "update_flake_lock_action";
  prebuildGuard = "github.repository == '${forge.owner}/${forge.name}' && github.ref == 'refs/heads/${repo.defaultBranch}' && (github.event_name == 'push' || github.event_name == 'workflow_dispatch')";
  prebuildEnv = {
    GITHUB_REPOSITORY = "\${{ github.repository }}";
    GITHUB_REF = "\${{ github.ref }}";
    GITHUB_SHA = "\${{ github.sha }}";
    GITHUB_EVENT_NAME = "\${{ github.event_name }}";
    GITHUB_RUN_ID = "\${{ github.run_id }}";
    GITHUB_RUN_ATTEMPT = "\${{ github.run_attempt }}";
  };
in
{
  perSystem =
    { pkgs, ... }:
    {
      files.file = {
        # Note there is no aarch64 job: link is x86_64 and this repo sets no
        # boot.binfmt.emulatedSystems anywhere, so the portable-package matrix
        # stays on GitHub's free native ARM runners.
        ${buildFilePath}.source = pkgs.writers.writeJSON "forgejo-actions-workflow-build.yaml" {
          name = "Build";
          on = {
            push.branches-ignore = [ ci.prebuild.deployBranch ];
            workflow_dispatch = { };
          };
          # Do not cancel default-branch publication transactions. Other refs
          # retain the existing superseded-run cancellation behavior.
          concurrency = {
            group = "build-\${{ github.ref }}";
            cancel-in-progress = "\${{ github.ref != 'refs/heads/${repo.defaultBranch}' }}";
          };
          # One job, not a matrix.
          #
          # The fan-out existed to pace the work across GitHub-hosted runners.
          # On a self-hosted runner with `capacity = 2` it is pure loss: 86
          # cells serialise two at a time, and each one evaluates the whole
          # flake just to look up its own attribute. Per-check reporting is
          # what the matrix was really buying, and commit statuses provide
          # that without a runner slot per check — a cached check now gets a
          # green light too, where before it cost a full job to discover
          # there was nothing to do.
          jobs = {
            ${ids.jobs.check} = {
              "if" = "\${{ github.ref != 'refs/heads/${ci.prebuild.deployBranch}' }}";
              outputs = lib.optionalAttrs config.linkCache.enable {
                prepared-run = "\${{ steps.prebuild.outputs.prepared-run }}";
              };
              runs-on = runner.name;
              # Under the 480 minutes that both the runner
              # (settings.runner.timeout in modules/link/forgejo-runner.nix) and
              # the server (actions.timeout.DEFAULT in modules/impa/forgejo.nix)
              # allow, so the job's own timeout fires first and Forgejo records a
              # clean timeout instead of reaping a zombie task ten minutes later.
              timeout-minutes = 420;
              env = {
                FORGE_API = "https://${forge.domain}/api/v1";
                FORGE_REPO = "\${{ github.repository }}";
                FORGE_SHA = "\${{ github.sha }}";
                # The same PAT the update-lock workflow pushes with. The run's
                # automatic token also carries repo write, but this one is known
                # to work against this instance's API and needs no experiment.
                FORGE_TOKEN = "\${{ secrets.FORGE_TOKEN }}";
                # Every status points at this one job. Per-check drill-down comes
                # from nix-fast-build's `::group::` markers instead, which the
                # runner rewrites to `##[group]` and Forgejo's log viewer folds.
                FORGE_TARGET_URL = "\${{ github.server_url }}/\${{ github.repository }}/actions/runs/\${{ github.run_number }}";
              };
              steps =
                sharedPreSteps
                ++ [
                  checkPins
                  {
                    name = "Seed pending statuses";
                    # One extra whole-flake `nix eval`, and worth it twice over: it
                    # puts a pending dot on every check before the first build
                    # starts, and it is the ground truth the final sweep needs — a
                    # failure to evaluate the root emits no per-attribute rows at
                    # all, only a non-zero exit, so without a seeded list those
                    # checks would be indistinguishable from checks that passed.
                    run = ''
                      set -euo pipefail

                      # Resolved once, into $GITHUB_ENV, so the pipe consumer in the
                      # next step is a plain exec rather than a third `nix run`.
                      CI_STATUS_BIN="$(nix ${nixArgs} build --no-link --print-out-paths .#forgejo-check-status)/bin/forgejo-check-status"
                      echo "CI_STATUS_BIN=$CI_STATUS_BIN" >> "$GITHUB_ENV"

                      # The seeded list and the evaluator's --select have to agree,
                      # or a check is either seeded and never resolved or resolved
                      # and never seeded. Both come off dispatchOnlyChecks here.
                      if [ "''${{ github.event_name }}" = workflow_dispatch ]; then
                        skip='[]'
                        echo 'CI_SELECT=${ci.mkSelectExpr [ ]}' >> "$GITHUB_ENV"
                      else
                        skip='${builtins.toJSON ci.dispatchOnlyChecks}'
                        echo 'CI_SELECT=${ci.mkSelectExpr ci.dispatchOnlyChecks}' >> "$GITHUB_ENV"
                      fi

                      nix ${nixArgs} eval --json .#checks.${runner.system} --apply builtins.attrNames \
                        | jq -c --argjson skip "$skip" 'map(select(IN($skip[]) | not))' \
                        | "$CI_STATUS_BIN" seed
                    '';
                  }
                  {
                    name = "nix-fast-build";
                    # No `continue-on-error` anywhere any more. It could only ever
                    # make the WHOLE step advisory, which is why `files:*` and
                    # `treefmt` could not fail a run — and why `treefmt` sat red on
                    # main unnoticed. The verdict now comes from the per-check
                    # ledger in the next step, against lib/ci.nix's
                    # gatingCheckPatterns.
                    #
                    # stdout is JSON Lines and nothing else; the human-readable
                    # build log is on stderr and still reaches the job log.
                    run = ''
                      set -uo pipefail

                      rc=0
                      # removeSuffix: the shared recipe ends in a newline, which
                      # would put the pipe on a line of its own — a syntax error,
                      # not a pipeline.
                      ${lib.removeSuffix "\n" fastBuild} | "$CI_STATUS_BIN" consume || rc=$?
                      echo "NFB_RC=$rc" >> "$GITHUB_ENV"
                    '';
                  }
                  {
                    name = "Report verdict";
                    # `always()` so a failed build still reconciles its statuses
                    # rather than leaving them pending. `''${NFB_RC:-1}`: if the
                    # step above died before writing it, that must not read as
                    # success.
                    "if" = "always()";
                    run = ''"$CI_STATUS_BIN" finish "''${NFB_RC:-1}"'';
                  }
                ]
                ++ lib.optionals config.linkCache.enable [
                  {
                    id = "prebuild";
                    name = "Prepare verified deployment closures";
                    "if" = "\${{ success() && ${prebuildGuard} }}";
                    env = prebuildEnv;
                    run = ''
                      set -euo pipefail
                      bin="$(nix ${nixArgs} build --no-update-lock-file --no-write-lock-file --no-link --print-out-paths .#link-prebuild)/bin/link-prebuild"
                      # The status ledger written by forgejo-check-status above;
                      # prepare refuses to run without a successful,
                      # realized link-prebuild check for this checkout.
                      "$bin" prepare --ledger "''${CI_STATUS_DIR:-''${RUNNER_TEMP:-$PWD}/ci-status}/resolved"
                      # Lock-aware maintenance, even with promotion disabled.
                      "$bin" prune
                    '';
                  }
                ];
            };
          }
          // lib.optionalAttrs config.linkCache.enable {
            promote = {
              needs = ids.jobs.check;
              runs-on = runner.name;
              timeout-minutes = 30;
              "if" =
                "\${{ needs.${ids.jobs.check}.result == 'success' && needs.${ids.jobs.check}.outputs.prepared-run != '' && vars.LINK_PREBUILD_PROMOTION == 'true' && ${prebuildGuard} }}";
              env = prebuildEnv // {
                FORGE_TOKEN = "\${{ secrets.FORGE_TOKEN }}";
                LINK_PREBUILD_PROMOTION = "\${{ vars.LINK_PREBUILD_PROMOTION }}";
                PREPARED_RUN = "\${{ needs.${ids.jobs.check}.outputs.prepared-run }}";
              };
              steps = sharedPreSteps ++ [
                {
                  name = "Promote verified revision with explicit lease";
                  run = ''
                    set -euo pipefail
                    bin="$(nix ${nixArgs} build --no-update-lock-file --no-write-lock-file --no-link --print-out-paths .#link-prebuild)/bin/link-prebuild"
                    "$bin" promote --run "$PREPARED_RUN"
                  '';
                }
              ];
            };
          };
        };

        # The automated lock bump, moved off GitHub Actions so the forge is the
        # only thing that writes to this repo. While both forges ran it, each
        # opened its own pull request from the same branch name and the GitHub
        # copy had to be merged back by hand.
        ${updateLockFilePath}.source = pkgs.writers.writeJSON "forgejo-actions-workflow-update-lock.yaml" {
          name = "Update Tack pins";
          on = {
            push.branches = [ repo.defaultBranch ];
            workflow_dispatch = { };
            # Forgejo only honours `schedule` on the default branch, which
            # is where this is generated, so the cadence matches the GitHub
            # workflow it replaces: every third day.
            schedule = [ { cron = "0 0 1-31/3 * *"; } ];
          };
          concurrency = {
            group = "update-flake-lock";
            cancel-in-progress = true;
          };
          jobs.update-flake-lock = {
            runs-on = runner.name;
            # Nothing here builds a host closure: Tack resolves pins and the
            # addon generator builds one small derivation. This stays inside
            # the runner's slice even while a build matrix is running beside it.
            timeout-minutes = 60;
            steps = [
              {
                # Main-push runs only refresh an existing bot PR. Scheduled and
                # manually dispatched runs also discover new input updates.
                id = "update-gate";
                name = "Discover update pull request";
                env.FORGE_TOKEN = "\${{ secrets.FORGE_TOKEN }}";
                run = ''
                  set -euo pipefail

                  tmpdir="$(mktemp -d)"
                  trap 'rm -rf "$tmpdir"' EXIT
                  pulls="$tmpdir/pulls.json"
                  curl_config="$tmpdir/curl.config"
                  printf 'header = "Authorization: token %s"\n' "$FORGE_TOKEN" > "$curl_config"
                  chmod 600 "$curl_config"
                  pr_index=""
                  gate_failed=false
                  code=transport-error

                  # Filter locally: Forgejo's list endpoint does not reliably
                  # support a head= query across versions.
                  if code="$(curl --config "$curl_config" -sS -o "$pulls" -w '%{http_code}' \
                    "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls?state=open&limit=50")" && [ "$code" = 200 ]; then
                    if ! jq -e 'type == "array"' "$pulls" > /dev/null; then
                      echo "Open pull-request response was not a JSON array; failing open." >&2
                      gate_failed=true
                    elif ! pr_index="$(jq -r --arg branch "${updateBranch}" \
                      '[.[] | select(.head.ref == $branch)] | first | .index // empty' "$pulls")"; then
                      echo "Could not parse the open pull-request list; failing open." >&2
                      pr_index=""
                      gate_failed=true
                    fi
                  else
                    echo "Pull-request discovery returned HTTP $code; failing open." >&2
                    gate_failed=true
                  fi

                  should_run=true
                  if [ "''${{ github.event_name }}" = push ] && [ "$gate_failed" = false ] && [ -z "$pr_index" ]; then
                    should_run=false
                  fi

                  {
                    echo "should-run=$should_run"
                    echo "pr-index=$pr_index"
                  } >> "$GITHUB_OUTPUT"
                '';
              }
              (steps.checkout // { "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}"; })
              (steps.installSshKey // { "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}"; })
              (steps.githubTokenRewrite // { "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}"; })
              {
                name = "Update Tack pins";
                "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}";
                env.GITHUB_TOKEN = "\${{ secrets.GH_TOKEN_FOR_UPDATES }}";
                run = ''
                  set -euo pipefail
                  git fetch origin "+refs/heads/${repo.defaultBranch}:refs/remotes/origin/${repo.defaultBranch}"
                  git switch -C "${updateBranch}" "origin/${repo.defaultBranch}"
                  base_sha="$(git rev-parse "origin/${repo.defaultBranch}")"
                  echo "UPDATE_BASE_SHA=$base_sha" >> "$GITHUB_ENV"
                  bash lib/update-pins.sh
                  bash lib/update-pins.sh --check
                '';
              }
              {
                # Mirror `just update`: keep the pinned Firefox addons in
                # lockstep with the flake bump so the automated PR doesn't
                # drift from a manual update.
                name = "Update Firefox addons";
                "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}";
                run = ''
                  nix run 'git+https://git.sr.ht/~rycee/mozilla-addons-to-nix' \
                    --option allow-import-from-derivation true \
                    -- pkgs/firefox-addons/addons.json pkgs/firefox-addons/generated.nix
                '';
              }
              {
                # peter-evans/create-pull-request is GitHub-API-only, so
                # the branch and the pull request are made by hand here.
                #
                # No build step first, on purpose: pushing the branch
                # triggers the Build workflow, which is the real gate.
                # That is also why this pushes with a PAT rather than the
                # run's automatic token — Forgejo suppresses workflow
                # triggers for pushes made with the automatic token, so
                # the bumped branch would never get built.
                name = "Open pull request";
                "if" = "\${{ steps.update-gate.outputs.should-run == 'true' }}";
                env = {
                  FORGE_USER = forge.owner;
                  FORGE_TOKEN = "\${{ secrets.FORGE_TOKEN }}";
                  PR_INDEX = "\${{ steps.update-gate.outputs.pr-index }}";
                };
                run = ''
                  set -euo pipefail

                  paths=(.tack/pins.lock.json pkgs/firefox-addons/generated.nix)
                  if ! git diff --cached --quiet; then
                    echo "Unexpected pre-staged changes; refusing to publish." >&2
                    exit 1
                  fi
                  if ! git diff --quiet -- . ':(exclude).tack/pins.lock.json' ':(exclude)pkgs/firefox-addons/generated.nix' ||
                     [ -n "$(git ls-files --others --exclude-standard)" ]; then
                    echo "Unexpected generated paths; refusing to publish." >&2
                    exit 1
                  fi

                  changed=false
                  if ! git diff --quiet -- "''${paths[@]}"; then
                    changed=true
                    git config user.name  "${owner.name}"
                    git config user.email "${owner.email}"
                    git diff --name-only -z -- "''${paths[@]}" > "$RUNNER_TEMP/infra-update-paths"
                    git add -- "''${paths[@]}"
                    # sha256sum, not cmp: diffutils is not on the runner PATH.
                    if [ "$(git diff --cached --name-only -z | sha256sum)" != "$(sha256sum < "$RUNNER_TEMP/infra-update-paths")" ]; then
                      echo "Staged paths differ from generated paths; refusing to commit." >&2
                      exit 1
                    fi
                    git commit -m "chore(deps): update tack pins and firefox addons"
                  fi

                  if [ "$changed" = false ] && [ -z "$PR_INDEX" ]; then
                    echo "Inputs and addon pins are already current; no open pull request or bot branch needs refreshing."
                    exit 0
                  fi

                  # checkout@v4 leaves an Authorization header pinned to the
                  # run's automatic token in the local config, and it wins
                  # over any credential helper. Drop it so the PAT below is
                  # what actually authenticates the push.
                  git config --local --unset-all \
                    'http.https://${forge.domain}/.extraheader' || true

                  # Via a credential file rather than a URL so the token never
                  # lands in git's argv on a machine the owner also uses.
                  tmpdir="$(mktemp -d)"
                  trap 'rm -rf "$tmpdir"' EXIT
                  creds="$tmpdir/credentials"
                  curl_config="$tmpdir/curl.config"
                  printf 'https://%s:%s@${forge.domain}\n' "$FORGE_USER" "$FORGE_TOKEN" > "$creds"
                  chmod 600 "$creds"
                  printf 'header = "Authorization: token %s"\n' "$FORGE_TOKEN" > "$curl_config"
                  chmod 600 "$curl_config"
                  git config --local credential.helper "store --file=$creds"

                  # checkout's fetch refspec may omit the bot branch. Discover
                  # it first so a missing ref is distinct from a failed remote
                  # query, and only discard stale tracking state on confirmation.
                  fetch_update_branch() {
                    remote_ref="refs/heads/${updateBranch}"
                    remote_branch="refs/remotes/origin/${updateBranch}"

                    if remote_advertisement="$(git ls-remote --exit-code --heads origin "$remote_ref")"; then
                      git fetch origin "+$remote_ref:$remote_branch"
                      UPDATE_BRANCH_LEASE="$(git rev-parse "$remote_branch")"
                      return
                    else
                      remote_status=$?
                      case "$remote_status" in
                        2)
                          git update-ref -d "$remote_branch"
                          UPDATE_BRANCH_LEASE=""
                          ;;
                        *)
                          echo "Could not discover remote ${updateBranch} (git ls-remote exited $remote_status)." >&2
                          return 1
                          ;;
                      esac
                    fi
                  }

                  pr_index_from_array() {
                    response="$1"
                    if ! jq -e 'type == "array"' "$response" > /dev/null; then
                      echo "Expected a JSON array from the pull-request API." >&2
                      return 1
                    fi
                    jq -r --arg branch "${updateBranch}" \
                      '[.[] | select(.head.ref == $branch)] | first | .index // empty' "$response"
                  }

                  if [ "$changed" = false ]; then
                    close_body="$tmpdir/close-pr.json"
                    close_code="$(curl --config "$curl_config" -sS -o "$close_body" -w '%{http_code}' \
                      -X PATCH "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls/$PR_INDEX" \
                      -H 'Content-Type: application/json' \
                      -d '{"state":"closed"}')"
                    case "$close_code" in
                      200)
                        echo "Closed superseded pull request #$PR_INDEX."
                        ;;
                      *)
                        echo "Could not close superseded pull request #$PR_INDEX (HTTP $close_code):" >&2
                        cat "$close_body" >&2
                        exit 1
                        ;;
                    esac

                    fetch_update_branch
                    if [ -n "$UPDATE_BRANCH_LEASE" ]; then
                      git push --force-with-lease="refs/heads/${updateBranch}:$UPDATE_BRANCH_LEASE" \
                        origin ":refs/heads/${updateBranch}"
                      echo "Deleted the superseded remote ${updateBranch} branch."
                    else
                      echo "The superseded remote ${updateBranch} branch is already absent."
                    fi
                    exit 0
                  fi

                  # Refetch immediately before pushing so stale generated output
                  # cannot overwrite a branch based on an older main revision.
                  git fetch origin "+refs/heads/${repo.defaultBranch}:refs/remotes/origin/${repo.defaultBranch}"
                  current_base="$(git rev-parse "origin/${repo.defaultBranch}")"
                  if [ "$current_base" != "$UPDATE_BASE_SHA" ]; then
                    echo "${repo.defaultBranch} advanced during generation; refusing to push stale output." >&2
                    exit 1
                  fi

                  fetch_update_branch
                  git push --force-with-lease="refs/heads/${updateBranch}:$UPDATE_BRANCH_LEASE" \
                    origin "${updateBranch}:refs/heads/${updateBranch}"

                  if [ -n "$PR_INDEX" ]; then
                    echo "Updated the head of existing pull request #$PR_INDEX."
                    exit 0
                  fi

                  body="$tmpdir/create-pr.json"
                  code="$(curl --config "$curl_config" -sS -o "$body" -w '%{http_code}' \
                    -X POST "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls" \
                    -H 'Content-Type: application/json' \
                    -d '${
                      builtins.toJSON {
                        head = updateBranch;
                        base = repo.defaultBranch;
                        title = "chore: update tack pins";
                        body = "Scheduled bump of `.tack/pins.lock.json` and the generated Firefox addon pins.";
                        assignees = [ owner.username ];
                      }
                    }')"

                  case "$code" in
                    201)
                      echo "Opened $(jq -r '.html_url' "$body")"
                      ;;
                    409)
                      # A concurrent run may have opened the same head after
                      # the gate. Re-query once before treating this as a race.
                      race_body="$tmpdir/race-open.json"
                      race_code="$(curl --config "$curl_config" -sS -o "$race_body" -w '%{http_code}' \
                        "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls?state=open&limit=50")"
                      if [ "$race_code" = 200 ]; then
                        if ! race_index="$(pr_index_from_array "$race_body")"; then
                          echo "Pull-request creation conflicted and the open-PR race response was invalid." >&2
                          exit 1
                        fi
                      else
                        echo "Pull-request creation conflicted and the open-PR race query returned HTTP $race_code; inspect Forgejo before retrying." >&2
                        exit 1
                      fi

                      if [ -n "$race_index" ]; then
                        echo "Pull request #$race_index appeared concurrently; its head was updated."
                        exit 0
                      fi

                      closed_body="$tmpdir/race-closed.json"
                      closed_code="$(curl --config "$curl_config" -sS -o "$closed_body" -w '%{http_code}' \
                        "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls?state=closed&limit=50")"
                      if [ "$closed_code" = 200 ]; then
                        if ! closed_index="$(pr_index_from_array "$closed_body")"; then
                          echo "Pull-request creation conflicted and the closed-PR response was invalid." >&2
                          exit 1
                        fi
                      else
                        echo "Pull-request creation conflicted; no open fixed-head PR was found, and the closed-PR query returned HTTP $closed_code. Inspect Forgejo before retrying." >&2
                        exit 1
                      fi

                      if [ -n "$closed_index" ]; then
                        reopen_body="$tmpdir/reopen-pr.json"
                        reopen_code="$(curl --config "$curl_config" -sS -o "$reopen_body" -w '%{http_code}' \
                          -X PATCH "https://${forge.domain}/api/v1/repos/${forge.owner}/${forge.name}/pulls/$closed_index" \
                          -H 'Content-Type: application/json' \
                          -d '{"state":"open"}')"
                        case "$reopen_code" in
                          200)
                            echo "Reopened fixed-head pull request #$closed_index after creation conflict."
                            ;;
                          *)
                            echo "Pull-request creation conflicted, and reopening fixed-head pull request #$closed_index failed (HTTP $reopen_code):" >&2
                            cat "$reopen_body" >&2
                            exit 1
                            ;;
                        esac
                      else
                        echo "Pull-request creation conflicted, but no open or closed PR with head ${updateBranch} was found; inspect the Forgejo pull requests and resolve the conflict." >&2
                        exit 1
                      fi
                      ;;
                    *)
                      echo "Unexpected HTTP $code from the pulls API:" >&2
                      cat "$body" >&2
                      exit 1
                      ;;
                  esac
                '';
              }
            ];
          };
        };
      };

      treefmt.settings.global.excludes = [
        buildFilePath
        updateLockFilePath
      ];
    };
}
