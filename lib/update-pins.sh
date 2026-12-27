#!/usr/bin/env bash
# Use the same independent toolchain locally and in CI, even with no infra lock.
set -euo pipefail

fail() {
	echo "update-pins: $*" >&2
	exit 1
}

cd "$(git rev-parse --show-toplevel)"
manifest=.tack/pins.toml
lock=.tack/pins.lock.json
render() {
	nix --extra-experimental-features 'nix-command pipe-operators' eval --offline --raw --file lib/render-pins.nix
}

# Byte-exact comparison via coreutils; CI runners need not ship diffutils/cmp.
same_file() {
	[[ -f $1 && -f $2 ]] || return 1
	local a b
	a=$(sha256sum <"$1") && b=$(sha256sum <"$2") && [[ $a == "$b" ]]
}

check_lock() {
	jq -e --slurpfile inputs "$1" '
    ($inputs[0] | map_values(.url)) as $urls |
    type == "object" and ."$declared" == $urls and
    (del(."$declared") | (keys == ($urls | keys)) and all(.[]; type == "object" and (.type | type == "string")))
  ' "$2" >/dev/null
}

# Emit a replacement only when the Determinate FlakeHub artifact matches.
# Tack accepts a separate tarball rev, but not a revCount URL parameter.
normalize_determinate_lock() {
	jq '
    (.determinate? | objects | select(.type == "tarball") | .url | strings |
      capture("\\A(?<url>https://api\\.flakehub\\.com/f/pinned/DeterminateSystems/determinate/[^/?#[:space:]]+/[^/?#[:space:]]+/source\\.tar\\.gz)\\?rev=(?<rev>[0-9a-fA-F]{40})&revCount=[0-9]+\\z")) as $pin |
    .determinate += $pin
  ' "$1"
}

# Only manifest contents from this repo are parsed. There is no flake eval here.
read_inputs() {
	INFRA_PIN_MANIFEST="$1" nix --extra-experimental-features nix-command eval --offline --impure --json --expr \
		'(builtins.fromTOML (builtins.readFile (builtins.getEnv "INFRA_PIN_MANIFEST"))).inputs'
}

check_only=false
if [[ ${1:-} == --check ]]; then
	[[ $# == 1 ]] || fail '--check takes no selectors'
	check_only=true
fi

umask 077
if "$check_only"; then
	tmp=$(mktemp -d)
else
	tmp=$(mktemp -d "$PWD/.tack-update.XXXXXX")
fi
guard=.tack/update-in-progress
owns_guard=false
promoting=false
cleanup() {
	if "$promoting"; then
		local rollback_failed=false
		# A candidate missing from the temp directory was already installed.
		if [[ ! -e $tmp/rendered.toml ]]; then
			mv -f -- "$tmp/old/pins.toml" "$manifest" || rollback_failed=true
		fi
		if [[ ! -e $tmp/candidate/pins.lock.json ]]; then
			if [[ -f $tmp/old/pins.lock.json ]]; then
				mv -f -- "$tmp/old/pins.lock.json" "$lock" || rollback_failed=true
			else
				rm -f -- "$lock" || rollback_failed=true
			fi
		fi
		if "$rollback_failed"; then
			echo "update-pins: rollback failed; recover original files from $tmp/old before removing $guard" >&2
			return 1
		fi
	fi
	if "$owns_guard"; then
		rmdir -- "$guard"
	fi
	rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! "$check_only"; then
	mkdir "$guard" || fail 'another update is running (remove .tack/update-in-progress only after confirming no updater is active)'
	owns_guard=true
fi
mkdir "$tmp/old" "$tmp/candidate"
render >"$tmp/rendered.toml"
read_inputs "$tmp/rendered.toml" >"$tmp/inputs.json"
if "$check_only"; then
	same_file "$tmp/rendered.toml" "$manifest" || fail 'generated manifest differs; run just update-pins'
	check_lock "$tmp/inputs.json" "$lock" || fail 'lock names or URLs differ from the generated manifest'
	exit 0
fi

cp -p -- "$manifest" "$tmp/old/pins.toml"
if [[ -f $lock ]]; then
	cp -p -- "$lock" "$tmp/old/pins.lock.json"
fi
cp -- .tack/default.nix "$tmp/candidate/default.nix"
if [[ -d .tack/patches ]]; then
	cp -R -- .tack/patches "$tmp/candidate/patches"
fi
cp -- "$tmp/rendered.toml" "$tmp/candidate/pins.toml"

if (($#)); then
	# Expand the same exact name/group semantics used by our flat Tack manifest;
	# never accept CLI flags (notably --accept) through the selector interface.
	: >"$tmp/selected"
	for selector; do
		[[ $selector =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] || fail "invalid pin or group: $selector"
		jq -er --arg selector "$selector" '
      to_entries[] | select(.key == $selector or .value.group == $selector) | .key
    ' "$tmp/inputs.json" >>"$tmp/selected" || fail "unknown pin or group: $selector"
	done
	jq -Rn '[inputs] | unique' <"$tmp/selected" >"$tmp/selected.json"
	read_inputs "$tmp/old/pins.toml" >"$tmp/old-inputs.json"
	jq -en --slurpfile old "$tmp/old-inputs.json" --slurpfile new "$tmp/inputs.json" \
		--slurpfile selected "$tmp/selected.json" '
    def unselected: with_entries(select(.key as $k | $selected[0] | index($k) | not));
    ($old[0] | keys) == ($new[0] | keys) and ($old[0] | unselected) == ($new[0] | unselected)
  ' >/dev/null || fail 'use a full update when adding/removing pins or editing declarations outside the selection'
	[[ -f $tmp/old/pins.lock.json ]] || fail 'use a full update to create a lock'
	cp -p -- "$tmp/old/pins.lock.json" "$tmp/candidate/pins.lock.json"
	# Tack writes only selected pins' diffs; keep the others through promotion.
	if [[ -d .tack/diffs ]]; then
		cp -R -- .tack/diffs "$tmp/candidate/diffs"
	fi
elif [[ -f $tmp/old/pins.lock.json ]]; then
	# Tack can retain departed lock nodes; prune only names removed from the
	# authoritative manifest, and only on the disposable full-update copy.
	jq --slurpfile inputs "$tmp/inputs.json" '
    with_entries(select(.key == "$declared" or (.key as $k | $inputs[0] | has($k)))) |
    if has("$declared") then
      ."$declared" |= with_entries(select(.key as $k | $inputs[0] | has($k)))
    else . end
  ' "$tmp/old/pins.lock.json" >"$tmp/candidate/pins.lock.json"
fi

bootstrap='tarball+https://releases.nixos.org/nixos/unstable/nixos-27.05pre1132319.e713fda5ec9f/nixexprs.tar.zst?narHash=sha256-SBSMjrMszjivAkz%2FppocNu6AF7GIxCeLJvV%2FV5C1fTg%3D#tack'
TACK_DIR="$tmp/candidate" nix --extra-experimental-features 'nix-command flakes' run \
	--option accept-flake-config false --no-write-lock-file "$bootstrap" -- update "$@"

same_file "$tmp/rendered.toml" "$tmp/candidate/pins.toml" || fail 'Tack rewrote the generated manifest'
same_file .tack/default.nix "$tmp/candidate/default.nix" || fail 'Tack rewrote the resolver'
normalize_determinate_lock "$tmp/candidate/pins.lock.json" >"$tmp/normalized.lock.json"
if [[ -s $tmp/normalized.lock.json ]]; then
	mv -- "$tmp/normalized.lock.json" "$tmp/candidate/pins.lock.json"
fi
check_lock "$tmp/inputs.json" "$tmp/candidate/pins.lock.json" || fail 'Tack did not lock exactly the declared names and URLs'
if (($#)); then
	jq -en --slurpfile old "$tmp/old/pins.lock.json" --slurpfile new "$tmp/candidate/pins.lock.json" \
		--slurpfile selected "$tmp/selected.json" '
    def unselected: with_entries(select(.key as $k | $selected[0] | index($k) | not));
    def parts: {nodes: (del(."$declared") | unselected), declared: ((."$declared" // {}) | unselected)};
    ($old[0] | parts) == ($new[0] | parts)
  ' >/dev/null || fail 'Tack changed a lock entry outside the selected names/groups'
fi

# Never replace newer local work; re-render to catch concurrent declaration edits.
same_file "$tmp/old/pins.toml" "$manifest" || fail 'manifest changed concurrently; retry'
if [[ -f $tmp/old/pins.lock.json ]]; then
	same_file "$tmp/old/pins.lock.json" "$lock" || fail 'lock changed concurrently; retry'
else
	[[ ! -e $lock ]] || fail 'lock appeared concurrently; retry'
fi
render >"$tmp/recheck.toml"
same_file "$tmp/rendered.toml" "$tmp/recheck.toml" || fail 'declarations changed concurrently; retry'

chmod 644 "$tmp/candidate/pins.lock.json" "$tmp/rendered.toml"
# Each replacement is atomic on its own. Roll back both if promotion fails
# or receives a trappable signal between replacements.
promoting=true
if ! same_file "$tmp/candidate/pins.lock.json" "$lock"; then
	mv -f -- "$tmp/candidate/pins.lock.json" "$lock"
fi
if ! same_file "$tmp/rendered.toml" "$manifest"; then
	mv -f -- "$tmp/rendered.toml" "$manifest"
fi
# Tack writes a combined diff per patched pin; the resolver verifies it.
if [[ -d $tmp/candidate/diffs ]]; then
	rm -rf -- .tack/diffs
	cp -R -- "$tmp/candidate/diffs" .tack/diffs
fi
promoting=false

# Evaluation requires patched trees in the store; a failure here keeps the new pins.
nix-build .tack -A _patched -o .tack/patched >/dev/null
