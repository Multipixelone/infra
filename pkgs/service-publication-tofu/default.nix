{
  backendConfig,
  coreutils,
  gitMinimal,
  gnugrep,
  jq,
  opentofu,
  util-linux,
  variablesConfig,
  writeShellApplication,
}:
writeShellApplication {
  name = "service-publication-tofu";
  runtimeInputs = [
    coreutils
    gitMinimal
    gnugrep
    jq
    opentofu
    util-linux
  ];
  text = ''
    repo_root=''${SERVICE_PUBLICATION_REPO_ROOT:-$(git rev-parse --show-toplevel)}
    tofu_root="$repo_root/infra/service-publication"
    backend_file=${backendConfig}
    variables_file=${variablesConfig}
    aws_credentials_env=''${SERVICE_PUBLICATION_AWS_CREDENTIALS_ENV:-/run/agenix/service-publication-state-credentials}
    cloudflare_api_env=''${SERVICE_PUBLICATION_CLOUDFLARE_API_ENV:-/run/agenix/service-publication-cloudflare-api}
    action=''${1:-plan}

    case "$action" in
    plan | adoption-plan | apply | output | import) ;;
    *)
      echo "usage: $0 {plan|adoption-plan|apply|output|import} [import arguments...]" >&2
      exit 2
      ;;
    esac

    for runtime_file in "$aws_credentials_env" "$cloudflare_api_env"; do
      if [[ ! -r $runtime_file ]]; then
        echo "service publication bootstrap blocker: unreadable runtime file $runtime_file" >&2
        exit 1
      fi
    done

    if ! grep -Eq '^[[:space:]]*use_lockfile[[:space:]]*=[[:space:]]*true([[:space:]]|$)' "$backend_file"; then
      echo "service publication refuses a backend without use_lockfile = true" >&2
      exit 1
    fi

    unset \
      AWS_ACCESS_KEY_ID \
      AWS_CONFIG_FILE \
      AWS_CONTAINER_CREDENTIALS_FULL_URI \
      AWS_CONTAINER_CREDENTIALS_RELATIVE_URI \
      AWS_DEFAULT_PROFILE \
      AWS_PROFILE \
      AWS_ROLE_ARN \
      AWS_SECRET_ACCESS_KEY \
      AWS_SESSION_TOKEN \
      AWS_SHARED_CREDENTIALS_FILE \
      AWS_WEB_IDENTITY_TOKEN_FILE \
      CLOUDFLARE_ACCOUNT_ID \
      CLOUDFLARE_API_KEY \
      CLOUDFLARE_API_TOKEN \
      CLOUDFLARE_API_USER_SERVICE_KEY \
      CLOUDFLARE_BASE_URL \
      CLOUDFLARE_EMAIL \
      CLOUDFLARE_USER_AGENT_OPERATOR_SUFFIX
    # Never trace assignments loaded from runtime credential files.
    set +x
    set -a
    # shellcheck disable=SC1090
    source "$variables_file"
    # shellcheck disable=SC1090
    source "$aws_credentials_env"
    # shellcheck disable=SC1090
    source "$cloudflare_api_env"
    set +a

    required_vars=(
      AWS_ACCESS_KEY_ID
      AWS_SECRET_ACCESS_KEY
      CLOUDFLARE_API_TOKEN
    )
    for variable in "''${required_vars[@]}"; do
      if [[ -z ''${!variable:-} ]]; then
        echo "service publication bootstrap blocker: $variable is unset" >&2
        exit 1
      fi
    done

    declarative_vars=(
      "TF_VAR_cloudflare_account_id:servicePublication.cloudflare.accountId"
      "TF_VAR_cloudflare_zone_id:servicePublication.cloudflare.zoneId"
      "TF_VAR_tunnel_name:servicePublication.cloudflare.tunnelName"
    )
    for declaration in "''${declarative_vars[@]}"; do
      variable=''${declaration%%:*}
      option=''${declaration#*:}
      if [[ -z ''${!variable:-} ]]; then
        echo "service publication bootstrap blocker: declarative Nix option $option is unset" >&2
        exit 1
      fi
    done
    if [[ $action == adoption-plan && ''${TF_VAR_bootstrap_complete:-} == true ]]; then
      echo "service publication adoption is complete; use the normal plan command" >&2
      exit 1
    fi
    if [[ $action != import && $action != adoption-plan && ''${TF_VAR_bootstrap_complete:-} != true ]]; then
      echo "service publication adoption gate is not complete" >&2
      exit 1
    fi

    # Provider plugin cache, so a cold checkout does not download the
    # Cloudflare provider again. It is private to the operator and used only
    # by this wrapper: SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR names it
    # explicitly, otherwise it is $XDG_CACHE_HOME/service-publication/tofu-plugins
    # (XDG_CACHE_HOME defaulting to ~/.cache). An ambient TF_PLUGIN_CACHE_DIR is
    # deliberately not inherited, since it may be shared with other projects.
    # OpenTofu takes a package from the cache only when it matches a checksum
    # in the checked-in .terraform.lock.hcl, and -lockfile=readonly stops init
    # from rewriting that file, so the cache cannot change what is trusted.
    unset TF_PLUGIN_CACHE_DIR TF_PLUGIN_CACHE_MAY_BREAK_DEPENDENCY_LOCK_FILE
    plugin_cache_dir=
    plugin_cache_explicit=0
    if [[ -n ''${SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR:-} ]]; then
      plugin_cache_dir=$SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR
      plugin_cache_explicit=1
    elif [[ ''${XDG_CACHE_HOME:-} == /* ]]; then
      plugin_cache_dir=$XDG_CACHE_HOME/service-publication/tofu-plugins
    elif [[ ''${HOME:-} == /* ]]; then
      plugin_cache_dir=$HOME/.cache/service-publication/tofu-plugins
    fi

    # Use the cache only when it is a real directory owned by this user and
    # writable by no one else. An explicitly named cache that fails this is an
    # error; a default one that cannot be prepared just disables caching.
    prepare_plugin_cache() {
      local dir=$1 owner mode data_home mirror resolved
      [[ $dir == /* ]] || {
        echo "provider plugin cache $dir is not an absolute path" >&2
        return 1
      }
      # OpenTofu warns that a cache that is also an implied filesystem mirror
      # breaks both mechanisms.
      resolved=$(realpath -m -- "$dir")
      if [[ $resolved/ == "$(realpath -m -- "$repo_root")"/* ]]; then
        echo "provider plugin cache $dir is inside the repository" >&2
        return 1
      fi
      data_home=''${XDG_DATA_HOME:-''${HOME:-}/.local/share}
      for mirror in "''${HOME:-}/.terraform.d/plugins" "$data_home/opentofu/plugins"; do
        if [[ $resolved == "$(realpath -m -- "$mirror")" ]]; then
          echo "provider plugin cache $dir is an implied OpenTofu filesystem mirror" >&2
          return 1
        fi
      done
      if [[ -L $dir ]]; then
        echo "provider plugin cache $dir is a symbolic link" >&2
        return 1
      fi
      if [[ ! -e $dir ]]; then
        if ! mkdir -p -- "$(dirname -- "$dir")" 2>/dev/null ||
          ! install -d -m 0700 -- "$dir" 2>/dev/null; then
          echo "could not create provider plugin cache $dir" >&2
          return 1
        fi
      fi
      if [[ ! -d $dir || -L $dir ]]; then
        echo "provider plugin cache $dir is not a directory" >&2
        return 1
      fi
      read -r owner mode < <(stat -c '%u %a' -- "$dir")
      if [[ $owner != "$(id -u)" ]] || ((8#$mode & 8#022)); then
        echo "provider plugin cache $dir must be owned by $(id -un) and not group- or world-writable (owner uid $owner, mode $mode)" >&2
        return 1
      fi
    }

    if [[ -n $plugin_cache_dir ]] && ! prepare_plugin_cache "$plugin_cache_dir"; then
      if ((plugin_cache_explicit)); then
        echo "refusing SERVICE_PUBLICATION_TOFU_PLUGIN_CACHE_DIR=$plugin_cache_dir" >&2
        exit 1
      fi
      echo "continuing without a provider plugin cache" >&2
      plugin_cache_dir=
    fi

    if [[ -n $plugin_cache_dir ]]; then
      export TF_PLUGIN_CACHE_DIR=$plugin_cache_dir
      # OpenTofu (>= 1.10) locks its cache entries itself, but only on
      # filesystems with working flock, and this checkout's .terraform is
      # shared by every run here too. Serialise init across this wrapper's
      # runs rather than depend on that.
      exec {plugin_cache_lock}>>"$plugin_cache_dir/.service-publication-init.lock"
      flock "$plugin_cache_lock"
    fi
    tofu -chdir="$tofu_root" init -reconfigure -backend-config="$backend_file" -lockfile=readonly
    if [[ -n $plugin_cache_dir ]]; then
      exec {plugin_cache_lock}>&-
    fi

    case "$action" in
    plan | adoption-plan | apply)
      plan_file=$(mktemp --tmpdir service-publication.XXXXXX.tfplan)
      plan_json=$(mktemp --tmpdir service-publication.XXXXXX.json)
      trap 'rm -f "$plan_file" "$plan_json"' EXIT

      plan_args=()
      if [[ $action == adoption-plan ]]; then
        plan_args+=( -var=bootstrap_complete=true )
      fi
      tofu -chdir="$tofu_root" plan -lock=true "''${plan_args[@]}" -out="$plan_file"
      tofu -chdir="$tofu_root" show -json "$plan_file" >"$plan_json"
      tofu -chdir="$tofu_root" show -no-color "$plan_file"

      replacement_count=$(jq '[.resource_changes[]? | select(.change.actions == ["delete", "create"] or .change.actions == ["create", "delete"])] | length' "$plan_json")
      if ((replacement_count > 0)); then
        echo "refusing $replacement_count resource replacement(s); reconcile imports or use an explicit reviewed migration" >&2
        exit 1
      fi

      dropped_ingress=$(jq -r '
        def ingress_hostnames: [ (.config.ingress? // [])[]? | .hostname? // empty ];
        [
          .resource_changes[]?
          | select(.type == "cloudflare_zero_trust_tunnel_cloudflared_config")
          | ((.change.before // {} | ingress_hostnames) - (.change.after // {} | ingress_hostnames))[]
        ]
        | unique[]
      ' "$plan_json")
      reviewed_removals=" ''${SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS:-} "
      reviewed_removals=''${reviewed_removals//,/ }
      unreviewed_removals=()
      while IFS= read -r ingress_hostname; do
        [[ -n $ingress_hostname ]] || continue
        [[ $reviewed_removals == *" $ingress_hostname "* ]] || unreviewed_removals+=("$ingress_hostname")
      done <<<"$dropped_ingress"
      if ((''${#unreviewed_removals[@]} > 0)); then
        {
          echo "this plan removes Tunnel ingress the registry does not model:"
          printf '  %s\n' "''${unreviewed_removals[@]}"
          echo "name every reviewed hostname in SERVICE_PUBLICATION_EXPECTED_INGRESS_REMOVALS (comma- or space-separated) to allow the removal"
        } >&2
        if [[ $action == apply ]]; then
          echo "refusing to silently unpublish those hostnames" >&2
          exit 1
        fi
        echo "WARNING: applying this plan would unpublish those hostnames" >&2
      fi

      if [[ $action == apply ]]; then
        if [[ ''${SERVICE_PUBLICATION_APPROVE:-} != APPLY ]]; then
          read -r -p "Type APPLY to apply this exact locked plan: " approval
          [[ $approval == APPLY ]] || {
            echo "apply cancelled" >&2
            exit 1
          }
        fi
        tofu -chdir="$tofu_root" apply -lock=true "$plan_file"
      fi
      ;;
    output)
      tofu -chdir="$tofu_root" output
      ;;
    import)
      shift
      if (($# != 1)); then
        echo "usage: $0 import RESOURCE_ADDRESS" >&2
        exit 2
      fi
      if [[ -z ''${SERVICE_PUBLICATION_IMPORT_ID:-} ]]; then
        read -r -s -p "Import ID (will not be echoed): " SERVICE_PUBLICATION_IMPORT_ID
        printf '\n' >&2
      fi
      [[ -n $SERVICE_PUBLICATION_IMPORT_ID ]] || {
        echo "import ID is empty" >&2
        exit 1
      }
      if [[ $1 == cloudflare_zero_trust_tunnel_cloudflared.managed \
        || $1 == cloudflare_zero_trust_tunnel_cloudflared_config.managed ]]; then
        declarative_account_id=''${TF_VAR_cloudflare_account_id:-}
        import_account=''${SERVICE_PUBLICATION_IMPORT_ID%%/*}
        import_tunnel_id=''${SERVICE_PUBLICATION_IMPORT_ID#*/}
        if [[ $SERVICE_PUBLICATION_IMPORT_ID != */* \
          || $import_account != "$declarative_account_id" \
          || -z $import_tunnel_id \
          || $import_tunnel_id == */* ]]; then
          echo "Tunnel and Tunnel configuration import IDs must be <account_id>/<tunnel_id> for the declarative Cloudflare account" >&2
          exit 1
        fi
      fi
      tofu -chdir="$tofu_root" import -lock=true -var=bootstrap_complete=true "$1" "$SERVICE_PUBLICATION_IMPORT_ID"
      unset SERVICE_PUBLICATION_IMPORT_ID
      ;;
    esac
  '';
  meta.description = "Run OpenTofu operations for service publication";
}
