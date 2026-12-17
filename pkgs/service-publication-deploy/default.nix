{
  bash,
  colmena,
  coreutils,
  curl,
  gitMinimal,
  gum,
  jq,
  nix-output-monitor,
  privilegeCommand ? "/run/wrappers/bin/sudo",
  python3,
  servicePublicationSmoke,
  servicePublicationTofu,
  openssh,
  servicePublicationValidate,
  sshCommand ? "ssh",
  stateDir ? "/var/lib/service-publication",
  writeShellApplication,
  writeText,
}:
let
  # Runs as root, so it is a fixed store file under an isolated interpreter
  # (-I -S: no environment, user site or cwd on the import path). Exit 0 with
  # exactly one tagged line, "missing" or "present <commit>", is the only
  # success; anything else is fatal to the caller. Only ENOENT on the state
  # directory or the ledger itself means missing: a symlink, a non-regular
  # file, a permission error or malformed content is never mistaken for it.
  ledgerProbe = writeText "service-publication-ledger-probe.py" ''
    import errno
    import os
    import re
    import stat
    import sys

    state_dir, leaf = sys.argv[1], sys.argv[2]
    flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW | os.O_NONBLOCK


    def fail(message):
        print("ledger probe: " + message, file=sys.stderr)
        sys.exit(2)


    def missing():
        print("missing")
        sys.exit(0)


    try:
        dir_fd = os.open(state_dir, flags | os.O_DIRECTORY)
    except OSError as error:
        if error.errno == errno.ENOENT:
            missing()
        fail("cannot open state directory " + state_dir + ": " + os.strerror(error.errno))
    try:
        fd = os.open(leaf, flags, dir_fd=dir_fd)
    except OSError as error:
        if error.errno == errno.ENOENT:
            missing()
        fail("cannot open " + state_dir + "/" + leaf + ": " + os.strerror(error.errno))
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            fail(state_dir + "/" + leaf + " is not a regular file")
        data = b""
        while len(data) <= 65:
            chunk = os.read(fd, 66)
            if not chunk:
                break
            data += chunk
    except OSError as error:
        fail("cannot read " + state_dir + "/" + leaf + ": " + os.strerror(error.errno))
    if not re.fullmatch(rb"(?:[0-9a-f]{40}|[0-9a-f]{64})\n?", data):
        fail(state_dir + "/" + leaf + " does not hold exactly one full commit id")
    print("present " + data.rstrip(b"\n").decode("ascii"))
  '';
in
writeShellApplication {
  name = "service-publication-deploy";
  runtimeInputs = [
    bash
    colmena
    coreutils
    curl
    gitMinimal
    jq
    nix-output-monitor
    openssh
    servicePublicationSmoke
    servicePublicationTofu
    servicePublicationValidate
  ];
  text = ''
    mode=''${1:-apply}
    case "$mode" in
    apply | plan-only) ;;
    *)
      echo "usage: $0 {apply|plan-only}" >&2
      exit 2
      ;;
    esac
    if [[ -n ''${2:-} || $# -gt 2 ]]; then
      echo "deployment does not accept a route filter; use service-publication-smoke for individual routes" >&2
      exit 2
    fi

    # Do not let ambient diagnostic settings leak into either deploy gate.
    unset SERVICE_PUBLICATION_ROUTE_FILTER SERVICE_PUBLICATION_ALLOW_UNPUBLISHED_DNS SERVICE_PUBLICATION_WAIT_FOR_EDGE_DNS

    repo_root=$(git rev-parse --show-toplevel)
    cd "$repo_root"

    registry=infra/service-publication/registry.json
    state_dir=${builtins.toJSON stateDir}
    privilege_command=${builtins.toJSON privilegeCommand}
    ssh_command=${builtins.toJSON sshCommand}
    revision_file="$state_dir/last-successful-revision"
    applied_revision_file=/etc/service-publication/revision

    stage() { printf '\n==> %s\n' "$1"; }

    # Prints "missing" or "present <commit>"; any other outcome is fatal.
    probe_ledger() {
      "$privilege_command" ${python3}/bin/python3 -I -S ${ledgerProbe} "$state_dir" last-successful-revision
    }

    write_revision() {
      local revision=$1
      "$privilege_command" install -d -m 0750 "$state_dir"
      printf '%s\n' "$revision" | "$privilege_command" tee "$revision_file" >/dev/null
    }

    # The same predicate deployment-tags.nix uses to build the colmena tag this
    # flow deploys, so the hosts checked here are the hosts that carry a
    # generated /etc/service-publication/revision. deployedByColmena carries
    # that module's hive-membership filter into the registry: a host declared
    # ahead of its install answers no SSH and is deployed by nothing, so
    # checking it would block every deploy until the hardware exists.
    publication_hosts() {
      jq -r '
        [(.routes // {})[].backend.host] as $backends
        | (.hosts // {})
        | to_entries[]
        | . as $host
        | select(
            $host.value.managedByNixOS
            and $host.value.deployedByColmena
            and (
              $host.value.capabilities.reverseProxy
              or $host.value.capabilities.internalDns
              or $host.value.capabilities.publicConnector
              or (($backends | index($host.key)) != null)
            )
          )
        | .key
      ' "$1" | sort -u
    }

    # Every addition/removal decision below is a diff against the ledger, and a
    # host is only described by that ledger while no generic deploy (just
    # rebuild, just colmena-apply, nh os switch) has shipped registry-derived
    # config behind this wrapper's back. Ask the hosts rather than trusting it.
    # For a routine change or addition a host may run the ledger or this deploy's
    # target inventory, in any mix; anything else is drift. When the deploy is
    # restricted (its reasons are passed in), only the ledger is accepted and
    # drift needs the explicit override, never a prompt. An unreadable host stops
    # the deploy even with the override.
    #
    # The probe reports through its exit status, never through stderr text:
    #   0   the file exists and was read (its content is on stdout)
    #   3   the file is genuinely absent: no entry under a searchable
    #       directory, or no directory at all (a host that predates tracking)
    #   4   the file (or its directory) exists but could not be read
    # ssh itself exits 255 on connection, authentication or host-key failure,
    # and any other status is an unexpected remote failure. Only 3 counts as
    # absence. It runs under /bin/sh -c so the remote login shell does not matter.
    assert_hosts_match_revisions() {
      local ledger=$1 ledger_registry=$2 restricted=$3
      local expected target hosts host applied status probe
      local revision_dir=''${applied_revision_file%/*}
      local revision_parent=''${revision_dir%/*}
      local drifted=() unreachable=() untracked=()
      expected=$(printf '%s' "$ledger_registry" | sha256sum | cut -d' ' -f1)
      # The generated revision is the registry without its trailing newline,
      # hashed exactly as the ledger registry is above.
      target=$(printf '%s' "$(<"$registry")" | sha256sum | cut -d' ' -f1)
      hosts=$(publication_hosts "$registry")
      # -e is also false when a component cannot be searched, so absence is
      # only concluded from a directory the probe can actually search.
      probe="if [ -e $applied_revision_file ] || [ -L $applied_revision_file ]; then cat $applied_revision_file || exit 4;"
      probe+=" elif [ ! -e $revision_dir ] && [ ! -L $revision_dir ] && [ -d $revision_parent ] && [ -x $revision_parent ]; then exit 3;"
      probe+=" elif [ -d $revision_dir ] && [ -x $revision_dir ]; then exit 3;"
      probe+=" else exit 4; fi"
      while read -r host; do
        [[ -n $host ]] || continue
        status=0
        applied=$("$ssh_command" -o BatchMode=yes -o ConnectTimeout=10 \
          "colmena.$host" "/bin/sh -c '$probe'") || status=$?
        case $status in
        0)
          if [[ -z $applied ]]; then
            unreachable+=("$host (the file exists but is empty)")
          elif [[ $applied == "$expected" ]]; then
            :
          elif [[ -z $restricted && $applied == "$target" ]]; then
            echo "$host already runs the target inventory $target" >&2
          else
            drifted+=("$host runs $applied")
          fi
          ;;
        3) untracked+=("$host") ;;
        4) unreachable+=("$host (the file exists but the remote read failed)") ;;
        255) unreachable+=("$host (ssh connection, authentication or host identity failed with status 255)") ;;
        *) unreachable+=("$host (the remote probe failed with unexpected status $status)") ;;
        esac
      done <<<"$hosts"

      if ((''${#untracked[@]} > 0)); then
        echo "no applied revision recorded on ''${untracked[*]}; they predate on-host revision tracking and this deploy installs it" >&2
      fi
      if ((''${#unreachable[@]} > 0)); then
        echo "could not read $applied_revision_file from ''${unreachable[*]}" >&2
        echo "fix SSH access or the revision file before retrying; SERVICE_PUBLICATION_IGNORE_HOST_REVISION=1 does not cover an unreadable host" >&2
        return 1
      fi
      if ((''${#drifted[@]} == 0)); then
        return 0
      fi
      local changed_sections summary drifted_line reconcile=" and reconcile the ledger"
      if [[ $allow_dirty == 1 ]]; then
        reconcile=
      fi
      changed_sections=$(printf '%s' "$ledger_registry" | jq -r --slurpfile new "$registry" '
        . as $old | ($new[0]) as $new
        | [(($old | keys) + ($new | keys)) | unique[] | select($old[.] != $new[.])] | join(", ")
      ')
      summary="public routes +$added/-$removed"
      if [[ -n $restricted ]]; then
        summary+="; $restricted"
      fi
      summary+="; changed sections: ''${changed_sections:-none}"
      {
        if [[ -n $restricted ]]; then
          echo "publication hosts have drifted from the ledger; this deploy includes $restricted, so only the ledger inventory is accepted"
        else
          echo "publication hosts run neither the ledger nor the target inventory"
        fi
        echo "  ledger:  $ledger ($expected)"
        if [[ -z $restricted ]]; then
          echo "  target:  $(git rev-parse --short HEAD) ($target)"
        fi
        for drifted_line in "''${drifted[@]}"; do
          echo "  drifted: $drifted_line"
        done
        echo "  ledger-to-target: $summary"
        if [[ -z $restricted ]]; then
          echo "  the drifted hosts' inventory contents are unknown; only their hashes were read"
        fi
      } >&2
      if [[ ''${SERVICE_PUBLICATION_IGNORE_HOST_REVISION:-} == 1 ]]; then
        echo "SERVICE_PUBLICATION_IGNORE_HOST_REVISION=1; classifying additions and removals against the ledger anyway" >&2
        return 0
      fi
      if [[ -z $restricted && -t 0 && -t 2 && ''${TERM:-dumb} != dumb ]]; then
        echo "Investigate unexplained drift before continuing." >&2
        if ${gum}/bin/gum confirm --default=false \
          --affirmative 'Redeploy' --negative 'Cancel' \
          'Redeploy every publication host from this tree?'; then
          return 0
        fi
        echo "Deployment cancelled." >&2
        return 1
      fi
      echo "the ledger no longer describes what every publication host runs, so additions and removals cannot be classified" >&2
      echo "review 'git diff $ledger -- $registry', then re-run with SERVICE_PUBLICATION_IGNORE_HOST_REVISION=1 to redeploy every host from this tree$reconcile" >&2
      return 1
    }

    allow_dirty=''${SERVICE_PUBLICATION_ALLOW_DIRTY:-}
    if [[ $mode == apply ]]; then
      if [[ $allow_dirty == 1 ]]; then
        echo "SERVICE_PUBLICATION_ALLOW_DIRTY=1; this run applies an uncommitted tree and will not record a successful revision" >&2
      elif [[ -n $(git status --porcelain --untracked-files=no) ]]; then
        echo "tracked files are modified or staged; the deploy applies the working tree but can only record HEAD, so commit first (or set SERVICE_PUBLICATION_ALLOW_DIRTY=1 to deploy without recording a revision)" >&2
        exit 1
      fi
    fi

    service-publication-validate

    if [[ $mode == plan-only ]]; then
      stage "review Cloudflare plan (no host deployment or apply)"
      service-publication-tofu plan
      exit 0
    fi

    # A missing ledger is the only state a first deploy may start from; an
    # unreadable or invalid one stops here even with SERVICE_PUBLICATION_BOOTSTRAP=1.
    if ! ledger_state=$(probe_ledger); then
      echo "could not read $revision_file; fix access or restore it before retrying (SERVICE_PUBLICATION_BOOTSTRAP=1 authorizes only a missing ledger)" >&2
      exit 1
    fi
    previous_revision=
    if [[ $ledger_state == missing ]]; then
      ledger_missing=1
    elif [[ $ledger_state =~ ^present\ ([0-9a-f]{40}|[0-9a-f]{64})$ ]]; then
      ledger_missing=0
      previous_revision=''${BASH_REMATCH[1]}
    else
      echo "unexpected ledger probe output for $revision_file; refusing to deploy" >&2
      exit 1
    fi

    if ((ledger_missing)); then
      if [[ ''${SERVICE_PUBLICATION_BOOTSTRAP:-} == 1 ]]; then
        echo "SERVICE_PUBLICATION_BOOTSTRAP=1: no local deployment history; all public routes treated as additions" >&2
      elif [[ -t 0 && -t 2 && ''${TERM:-dumb} != dumb ]]; then
        bootstrap_public=$(jq '[.routes | to_entries[] | select(.value.public)] | length' "$registry")
        {
          echo "No local deployment history at $revision_file"
          echo "Commit $(git rev-parse --short HEAD) · Public routes: $bootstrap_public (all treated as additions)"
          if [[ $allow_dirty == 1 ]]; then
            echo "Uncommitted changes: this run will not be recorded."
          fi
          echo "Deployed before? Cancel and restore the last successful revision."
        } >&2
        if ! ${gum}/bin/gum confirm --default=false \
          --affirmative 'Run first deploy' --negative 'Cancel' \
          'Run the first service publication deploy?'; then
          echo "Deployment cancelled." >&2
          exit 1
        fi
      else
        echo "No local deployment history at $revision_file. Confirm in a terminal, set SERVICE_PUBLICATION_BOOTSTRAP=1, or restore the ledger." >&2
        exit 1
      fi
      previous_public='[]'
      previous_origins='{}'
      previous_ingress='{}'
      previous_canonical='{}'
    else
      if ! git cat-file -e "$previous_revision^{commit}" 2>/dev/null; then
        echo "$revision_file names $previous_revision, which is not a commit in this repository; fetch it or restore the correct ledger before retrying" >&2
        exit 1
      fi
      if ! previous_registry=$(git show "$previous_revision:$registry"); then
        echo "could not read $registry at the ledger revision $previous_revision" >&2
        exit 1
      fi
      previous_public=$(printf '%s' "$previous_registry" | jq -c '[.routes | to_entries[] | select(.value.public) | .key] | sort')
      previous_origins=$(printf '%s' "$previous_registry" | jq -c '.routes | with_entries(select(.value.public)) | map_values(.proxy)')
      previous_ingress=$(printf '%s' "$previous_registry" | jq -c '.cloudflare.tunnel.ingressHost')
      previous_canonical=$(printf '%s' "$previous_registry" | jq -c '.applications | map_values(.canonical)')
    fi
    current_public=$(jq -c '[.routes | to_entries[] | select(.value.public) | .key] | sort' "$registry")
    current_origins=$(jq -c '.routes | with_entries(select(.value.public)) | map_values(.proxy)' "$registry")
    current_ingress=$(jq -c '.cloudflare.tunnel.ingressHost' "$registry")

    added=$(jq -n --argjson old "$previous_public" --argjson new "$current_public" '$new - $old | length')
    removed=$(jq -n --argjson old "$previous_public" --argjson new "$current_public" '$old - $new | length')
    if ((added > 0 && removed > 0)); then
      echo "mixed publication additions/removals require separate reviewed deployments" >&2
      exit 1
    fi
    # The tofu wrapper refuses any Tunnel ingress removal it was not told to expect;
    # the withdrawn public routes of this deploy are exactly the reviewed exception.
    # An operator can name further hostnames in the environment, per the runbook,
    # for a removal the registry cannot model: a hostname left live in Cloudflare
    # by a canonical rename is absent from both sides of the registry diff, so
    # nothing derivable here would ever produce it. Those names are added to the
    # derived set rather than replacing it, so every other removal stays refused.
    operator_ingress_removals=''${SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS:-}
    SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS=$(jq -rn \
      --argjson old "$previous_public" \
      --argjson new "$current_public" \
      --argjson canonical "$previous_canonical" \
      --arg operator "$operator_ingress_removals" '
      [($old - $new)[] | $canonical[split("/")[0]] // empty]
      + ($operator | split("[,[:space:]]+"; null) | map(select(. != "")))
      | unique | join(",")
    ')
    export SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS
    if [[ -n $operator_ingress_removals ]]; then
      echo "SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS names ingress the registry does not model; this deploy allows removing: $SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS" >&2
    fi
    origin_moves=$(jq -n --argjson old "$previous_origins" --argjson new "$current_origins" '
      [$old | keys[] as $key | select($new[$key] != null and $new[$key] != $old[$key])] | length
    ')
    if ((origin_moves > 0)) || [[ $previous_ingress != '{}' && $previous_ingress != "$current_ingress" ]]; then
      if ! printf '%s\n' "$previous_registry" | bash ${./move-guard.bash} "$registry"; then
        echo "proxy/connector moves require the runbook's explicit overlap, dual-connector verification, and observation interval" >&2
        exit 1
      fi
    fi

    # Hosts are checked only now, once the ledger diff says whether this deploy
    # is routine (a host may already run the target) or restricted (only the
    # ledger is accepted), and still before anything is built or changed.
    if ((!ledger_missing)); then
      canonical_changes=$(printf '%s' "$previous_registry" | jq -c --slurpfile new "$registry" '
        ($new[0]) as $new
        | [(.applications // {} | to_entries[]
            | select(.value.public and $new.applications[.key] != null
                and $new.applications[.key].canonical != .value.canonical) | .key)]
          + [(.routes // {} | to_entries[]
            | select(.value.public and $new.routes[.key] != null
                and $new.routes[.key].canonical != .value.canonical) | .key)]
        | unique
      ')
      connector_change=$(printf '%s' "$previous_registry" | jq --slurpfile new "$registry" \
        '.cloudflare.tunnel.connectorHosts != $new[0].cloudflare.tunnel.connectorHosts')
      restrictions=()
      ((removed > 0)) && restrictions+=("$removed public route removal(s)")
      [[ $canonical_changes != '[]' ]] && restrictions+=("canonical hostname changes for existing public $canonical_changes")
      [[ -n $operator_ingress_removals ]] && restrictions+=("explicit ingress removals")
      [[ $connector_change == true ]] && restrictions+=("a connector host change")
      [[ $previous_ingress != "$current_ingress" ]] && restrictions+=("an ingress host move")
      ((origin_moves > 0)) && restrictions+=("$origin_moves public proxy move(s)")
      restricted=
      if ((''${#restrictions[@]} > 0)); then
        restricted=$(printf '%s, ' "''${restrictions[@]}")
        restricted=''${restricted%, }
      fi
      assert_hosts_match_revisions "$previous_revision" "$previous_registry" "$restricted"
    fi

    # Publishing a new application adds a SAN, so the switch queues a fresh
    # DNS-01 order and nginx keeps serving the previous certificate until lego
    # finishes and reloads it, which takes about a minute. The smoke probes
    # verify TLS exactly the way every other client does, which is the point of
    # them, so a probe run inside that window fails on a certificate that is
    # merely not issued yet. Wait on the certificate here rather than giving the
    # probes retries, which would also mask a genuinely broken origin.
    tls_targets_tsv=$(jq -r '
      .internalProbes[]
      | ([.hostname, .proxyAddress], (select(.alias != null) | [.alias, .proxyAddress]))
      | @tsv
    ' "$registry" | sort -u)
    tls_targets=()
    if [[ -n $tls_targets_tsv ]]; then
      mapfile -t tls_targets <<<"$tls_targets_tsv"
    fi

    # Wall-clock milliseconds. EPOCHREALTIME's separator follows the locale,
    # so keep only its digits (always six fractional ones).
    now_ms() {
      local now=$EPOCHREALTIME
      now=''${now//[!0-9]/}
      echo $((10#$now / 1000))
    }

    ms_as_seconds() { printf '%d.%03d' $(($1 / 1000)) $(($1 % 1000)); }

    # One TLS attempt against a name pinned to an address. Only the
    # certificate verdict matters, so any HTTP status counts as ready. Prints
    # curl's exit status; 35 (handshake) and 60 (verification) mean the
    # certificate is not usable yet. Any other failure is left to the smoke
    # probes, which name the offending route far more precisely than a wait
    # here could.
    tls_attempt() {
      local name=$1 address=$2 max_time=$3 status=0
      curl --silent --head --output /dev/null --max-time "$max_time" \
        --resolve "$name:443:$address" "https://$name/" >/dev/null 2>&1 || status=$?
      echo "$status"
    }

    tls_pending_reason() {
      case $1 in
      35) echo "TLS handshake failed, curl 35" ;;
      60) echo "certificate did not verify, curl 60" ;;
      esac
    }

    # SERVICE_PUBLICATION_TLS_READY_TIMEOUT bounds the whole wait in real
    # elapsed seconds, probe time included, measured from the start of the
    # first sweep. That sweep always makes exactly one attempt per
    # name/address pair, even if it alone outlasts the timeout, so 0 means a
    # single readiness sweep with no waiting. After it only the pairs still
    # failing TLS are retried, and no sleep or attempt runs past the deadline:
    # each is cut to the time left, and none starts with under a second left.
    wait_for_certificates() {
      local timeout=''${SERVICE_PUBLICATION_TLS_READY_TIMEOUT:-180}
      if [[ ! $timeout =~ ^[0-9]+$ ]]; then
        echo "SERVICE_PUBLICATION_TLS_READY_TIMEOUT must be a whole number of seconds, got '$timeout'" >&2
        return 1
      fi
      timeout=$((10#$timeout))
      local attempt_ms=5000 sleep_ms=5000 min_slot_ms=1000
      local start deadline remaining slot target name address status i
      local -A pending_status=()
      local pending=() still=() described=()
      start=$(now_ms)
      deadline=$((start + timeout * 1000))

      for target in "''${tls_targets[@]}"; do
        IFS=$'\t' read -r name address <<<"$target"
        status=$(tls_attempt "$name" "$address" "$(ms_as_seconds "$attempt_ms")")
        case $status in
        35 | 60)
          pending+=("$target")
          pending_status[$target]=$status
          ;;
        esac
      done

      describe_pending() {
        described=()
        for target in "''${pending[@]}"; do
          IFS=$'\t' read -r name address <<<"$target"
          described+=("$name at $address ($(tls_pending_reason "''${pending_status[$target]}"))")
        done
      }

      if ((''${#pending[@]} > 0 && timeout > 0)); then
        describe_pending
        echo "waiting up to ''${timeout}s for the certificate covering: ''${described[*]}" >&2
      fi

      while ((''${#pending[@]} > 0)); do
        remaining=$((deadline - $(now_ms)))
        ((remaining >= min_slot_ms)) || break
        # Never sleep away the last attempt slot.
        slot=$((remaining - min_slot_ms))
        slot=$((slot < sleep_ms ? slot : sleep_ms))
        sleep "$(ms_as_seconds "$slot")"

        still=()
        for ((i = 0; i < ''${#pending[@]}; i++)); do
          target=''${pending[i]}
          remaining=$((deadline - $(now_ms)))
          if ((remaining < min_slot_ms)); then
            # Out of time: this pair and the rest keep their last verdict.
            still+=("''${pending[@]:i}")
            break
          fi
          slot=$((remaining < attempt_ms ? remaining : attempt_ms))
          IFS=$'\t' read -r name address <<<"$target"
          status=$(tls_attempt "$name" "$address" "$(ms_as_seconds "$slot")")
          case $status in
          35 | 60)
            still+=("$target")
            pending_status[$target]=$status
            ;;
          esac
        done
        pending=("''${still[@]}")
      done

      ((''${#pending[@]} > 0)) || return 0
      describe_pending
      echo "certificate still does not verify after $(ms_as_seconds $(($(now_ms) - start)))s (timeout ''${timeout}s) for: ''${described[*]}" >&2
      return 1
    }

    run_local_smoke() {
      env -u SERVICE_PUBLICATION_BLOCKY_ADDRESS \
        SERVICE_PUBLICATION_REGISTRY="$repo_root/$registry" service-publication-smoke "$@"
    }

    # The subshell scopes the phase flags to this LAN probe and the trusted VPN
    # runner. An SSH-based runner must forward them to its VPN client itself.
    run_internal_smoke() (
      case "$1" in
      pre-publication) export SERVICE_PUBLICATION_ALLOW_UNPUBLISHED_DNS=1 ;;
      final) export SERVICE_PUBLICATION_WAIT_FOR_EDGE_DNS=1 ;;
      *) return 2 ;;
      esac
      wait_for_certificates
      run_local_smoke lan
      if [[ -z ''${SERVICE_PUBLICATION_VPN_PROBE_COMMAND:-} ]]; then
        echo "no SERVICE_PUBLICATION_VPN_PROBE_COMMAND set; the VPN view stays unproven for this run" >&2
        return 0
      fi
      bash -c "$SERVICE_PUBLICATION_VPN_PROBE_COMMAND"
    )

    run_external_smoke() {
      if [[ -z ''${SERVICE_PUBLICATION_EXTERNAL_PROBE_COMMAND:-} ]]; then
        # The probe resolves public hostnames through the public resolver and pins
        # curl to that address, so it reaches the real edge even from the LAN. Only
        # the source address stays local; set the variable to a runner outside the
        # network for changes that have to prove a foreign client path too.
        echo "no SERVICE_PUBLICATION_EXTERNAL_PROBE_COMMAND set; verifying the edge from here against the public resolver" >&2
        run_local_smoke external
        return
      fi
      bash -c "$SERVICE_PUBLICATION_EXTERNAL_PROBE_COMMAND"
    }

    # Colmena can evaluate, build and activate each node as soon as that node is
    # ready, so `colmena apply` alone does not guarantee that every node builds
    # before any of them is activated. A node that fails to evaluate or build
    # could then leave the deploy half applied, and in the withdrawal branch
    # that would happen after Cloudflare publication had already been taken
    # down. This separate build of every node is the barrier: it forces those
    # failures here, before anything external or on a host has changed.
    #
    # On a terminal the barrier builds the same derivations through
    # nix-output-monitor, so the operator sees one live tree for every host
    # instead of Colmena's per-node spinners. The plan below is read from the
    # flake's colmenaHive, the same hive Colmena loads: the `service-publication`
    # tag over hive.deploymentConfig is how `--on @service-publication` selects
    # (a glob without metacharacters matches only that tag), and
    # hive.evalSelectedDrvPaths is the attribute Colmena's own evaluator reads
    # the system profiles from (hive schema v0.5). The build stays local, as
    # `colmena build` realises a profile without buildOnTarget locally, and
    # --no-link leaves no result symlink, as Colmena keeps none without
    # --keep-result. Anything that would make `colmena build` do something else
    # (remote builders from meta.machinesFile, buildOnTarget, deployment keys
    # Colmena validates before building, another hive schema) keeps the plain
    # colmena build, and so does any output that is not a terminal. An
    # evaluation or build failure stops the deploy exactly as before.
    prebuild_plan_expr='
      hive:
      let
        tag = "service-publication";
        schema = hive.__schema or null;
      in
      if schema != "v0.5" then
        {
          supported = false;
          reason = "the colmenaHive schema is " + builtins.toJSON schema + ", not v0.5";
        }
      else
        let
          configs = hive.deploymentConfig;
          config = name: builtins.getAttr name configs;
          selected = builtins.filter (name: builtins.elem tag (config name).tags) (builtins.attrNames configs);
          machinesFile = hive.metaConfig.machinesFile or null;
          unsupported =
            (if machinesFile != null then [ "meta.machinesFile sends builds to remote builders" ] else [ ])
            ++ builtins.concatMap (
              name:
              (if (config name).buildOnTarget then [ (name + " sets deployment.buildOnTarget") ] else [ ])
              ++ (if builtins.attrNames (config name).keys != [ ] then [ (name + " declares deployment.keys") ] else [ ])
            ) selected;
        in
        if unsupported != [ ] then
          {
            supported = false;
            reason = builtins.concatStringsSep "; " unsupported;
          }
        else
          {
            supported = true;
            drvPaths = hive.evalSelectedDrvPaths selected;
          }
    '

    prebuild_with_colmena() {
      colmena build --evaluator streaming --on @service-publication
    }

    prebuild_publication_hosts() {
      if [[ ! -t 2 || ''${TERM:-dumb} == dumb ]]; then
        prebuild_with_colmena
        return
      fi
      local plan supported reason drv_text host drv ticker
      local started=$SECONDS eval_status=0
      local built_hosts=() installables=()
      echo "evaluating publication host derivations (this can take a few minutes; the live build tree starts next)" >&2
      (
        while sleep 10 >/dev/null 2>&1; do
          printf '  still evaluating publication hosts (%ds elapsed)\n' "$((SECONDS - started))"
        done
      ) >&2 &
      ticker=$!
      plan=$(nix --extra-experimental-features 'nix-command flakes' eval --json \
        "$repo_root#colmenaHive" --apply "$prebuild_plan_expr") || eval_status=$?
      kill "$ticker" 2>/dev/null || true
      wait "$ticker" 2>/dev/null || true
      ((eval_status == 0)) || return "$eval_status"
      supported=$(jq -r '.supported' <<<"$plan") || return 1
      if [[ $supported != true ]]; then
        reason=$(jq -r '.reason' <<<"$plan") || return 1
        echo "building through colmena without the live build tree: $reason" >&2
        prebuild_with_colmena
        return
      fi
      drv_text=$(jq -r '.drvPaths | to_entries[] | "\(.key)\t\(.value)"' <<<"$plan") || return 1
      if [[ -z $drv_text ]]; then
        echo "no host carries the service-publication tag; nothing to build" >&2
        return 0
      fi
      while IFS=$'\t' read -r host drv; do
        if [[ $drv != /*.drv ]]; then
          echo "the hive returned $drv for $host, which is not a store derivation" >&2
          return 1
        fi
        built_hosts+=("$host")
        installables+=("$drv^*")
      done <<<"$drv_text"
      echo "building ''${built_hosts[*]}" >&2
      nom build --extra-experimental-features nix-command --no-link "''${installables[@]}"
    }

    stage "build every publication host before touching external state"
    if ! prebuild_publication_hosts; then
      echo "a publication host failed to build; no external change has been made yet and no host was deployed" >&2
      exit 1
    fi

    if ((removed > 0)); then
      stage "withdraw external reachability before local removal"
      service-publication-tofu apply
      stage "deploy generated NixOS service configuration"
      colmena apply --evaluator streaming --on @service-publication
    else
      stage "deploy generated NixOS service configuration"
      colmena apply --evaluator streaming --on @service-publication
      stage "prove LAN origin readiness (and the VPN view when a probe is configured) before publication"
      run_internal_smoke pre-publication
      stage "apply Access-protected Cloudflare publication"
      service-publication-tofu apply
    fi

    stage "run complete internal and external smoke verification"
    run_internal_smoke final
    public_count=$(jq -n --argjson routes "$current_public" '$routes | length')
    if ((public_count > 0 || removed > 0)); then
      run_external_smoke
    else
      echo "registry publishes no public routes and none were withdrawn; skipping external smoke verification" >&2
    fi

    if [[ $allow_dirty == 1 ]]; then
      echo "service publication deployment succeeded from an uncommitted tree; refusing to record HEAD as the applied revision" >&2
      echo "$revision_file still names the last committed deployment; deploy from a committed tree before relying on addition/removal classification" >&2
      exit 0
    fi

    revision=$(git rev-parse HEAD)
    write_revision "$revision"
    echo "service publication deployment succeeded at $revision"
  '';
  meta.description = "Run the full service publication deploy flow";
}
