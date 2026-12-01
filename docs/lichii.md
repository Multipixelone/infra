# Lichii package and updates

[`modules/gaming/lichii.nix`](../modules/gaming/lichii.nix) builds
`packages.x86_64-linux.lichii` from the `lichii` source pin (`type = "fetch"`)
and passes its locked revision to the package. The declaration targets upstream
`nx2`; the build does **not** automatically follow branch HEAD. The module does
not install the package on a host.

## Current source and release reference

Read the exact source pin for **this checkout** from the infra root:

```sh
jq '.lichii | {rev, narHash}' .tack/pins.lock.json
```

The following is the historical `build-125` comparison, not a release match for
every later pin. [`pkgs/lichii/default.nix`](../pkgs/lichii/default.nix) still
sets the `build-125` tag; that label is not evidence that the current revision
matches the reference asset.

- Official repository: <https://github.com/zortos293/Lichii>
- Development branch: `nx2` (not `master`).
- Source revision compared: `cbb512ee7a9de9d9dbe2f865ec2e468888503214`.
- Source NAR hash at that revision: `sha256-kHXFnYkvuNjorCKvfhvMI9x12hfpUx4OeTVtEo1GUqQ=`.
- Matching release at that revision: `build-125`, a prerelease.
- Official non-PGO reference asset: `lichii-linux-x86_64.AppImage` from
  <https://github.com/zortos293/Lichii/releases/tag/build-125>.
- Payload recorded for that reference: 111946232 bytes;
  SHA-256 `877d8b9e00b809b2ea643b7862df319cdcc5a5e8d43bff3630f0acef3a586b74`.

The AppImage hash is **not** the source input's NAR hash. This package compiles
`inputs.lichii`; it does not install the reference AppImage. A source revision
matching a release does not imply byte-identical binaries or game compatibility.
Only use the official repository; upstream warns against unrelated download sites.

## Deliberate update procedure

1. Start in an isolated infra worktree and inspect `git status --short`.
   Preserve unrelated changes and record the existing `lichii` lock entry.
2. Query the official repository's `nx2` HEAD (for example,
   `git ls-remote https://github.com/zortos293/Lichii.git refs/heads/nx2`).
   Record the full commit SHA; never infer HEAD from the latest stable release.
3. Inspect recent official releases, including prereleases. Resolve their tags
   to commits and compare with the recorded branch HEAD. If no release matches,
   explicitly report **release assets lag nx2 HEAD**, including both SHAs.
   Continue with a reviewed source build at the chosen HEAD, or stop for a
   decision; never silently substitute an older binary. An AppImage wrapper,
   if separately introduced later, would remain pinned and would not follow HEAD.
4. If checking a release asset, download the matching build's exact official
   asset and independently compute its payload hash and size. Compare with
   published metadata. Never carry over a previous build's hash or confuse it
   with a source NAR hash.
5. Run **`just update-pins lichii`** from the infra root. A revision bump on
   `nx2` needs no declaration edit. If the source URL changes, edit
   `tack.inputs.lichii` in the owning module first; the same writer renders
   `.tack/pins.toml` and updates `.tack/pins.lock.json`. Verify the locked `rev`
   and `narHash`. If HEAD moved, reconcile it explicitly rather than accepting
   an unreviewed commit.
6. Inspect upstream `cpmfile.json`, patches, CMake download paths and dependency
   gitlinks. Update local fixed-output dependency sources as needed. Keep
   required submodules pinned; do not enable configure-time downloads or CI
   binary fallbacks. Review the semantic pin diff: only `lichii` may change,
   including its `$declared` entry if its URL changed. Update the version/build
   metadata and record any new release comparison separately.
7. Delegate a scoped `nix build --no-link .#packages.x86_64-linux.lichii` through
   `agent-run-long` (see `docs/skills/agent-run-long/SKILL.md`). Verify the package
   consumes `inputs.lichii`, package/check identity, metadata and runtime library
   resolution. Do not run a full flake or host build for this package update.
8. Smoke-test only noninteractive CLI help/version with fresh temporary HOME
   and all XDG directories, empty working directory, no display/DBus sockets,
   and network isolation. Upstream initialization can write configuration even
   for help/version. Never point tests at real Eden/Lichii data.
9. Run repository hooks, review generated files and lock scope, and commit the
   logical change using Conventional Commits. Report exact pins, validation
   results and limitations. No activation, deployment or push is part of this
   procedure.

## Runtime boundaries

The updater is disabled at source build time; updates are managed through Nix.
Upstream retains Eden's XDG configuration/data locations. Normal application
launches can therefore access existing emulator data; the package is not a
security sandbox or a data migration. It provides no firmware, keys, ROMs,
save configuration, host enablement, or gameplay verification.
