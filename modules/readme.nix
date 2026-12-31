{ config, lib, ... }:
{
  config = {
    text.readme = {
      order = [
        "intro"
        "badges"
        "ci-badges"
        "about"
        "hosts"
        "structure"
        "commands"
        "wrappers"
        "packages"
        "minecraft"
        "dendritic"
        "github-actions"
        "files"
      ];

      parts.intro =
        # markdown
        ''
          <h1 align="center">${config.flake.meta.repo.name} ❄️</h1>
        '';

      parts.badges =
        let
          inherit (config.flake.meta.repo) owner name defaultBranch;
          repoUrl = "https://github.com/${owner}/${name}";
        in
        # markdown
        ''
          <div align="center">

          [![License](https://img.shields.io/github/license/${owner}/${name}?style=for-the-badge&logo=creativecommons&color=cba6f7&labelColor=313244&logoColor=cdd6f4)](${repoUrl}/blob/${defaultBranch}/LICENSE)
          ![Nix](https://img.shields.io/badge/nix-flakes-89b4fa?style=for-the-badge&logo=nixos&labelColor=313244&logoColor=cdd6f4)
          [![Flake Parts](https://img.shields.io/badge/flake-parts-94e2d5?style=for-the-badge&logo=data:image/svg+xml;base64,PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiIHN0YW5kYWxvbmU9Im5vIj8+CjwhLS0gQ3JlYXRlZCB3aXRoIElua3NjYXBlIChodHRwOi8vd3d3Lmlua3NjYXBlLm9yZy8pIC0tPgoKPHN2ZwogICB3aWR0aD0iMzcuMzcyOTFtbSIKICAgaGVpZ2h0PSI0NS4zMTE5NzRtbSIKICAgdmlld0JveD0iMCAwIDM3LjM3MjkwOSA0NS4zMTE5NzMiCiAgIHZlcnNpb249IjEuMSIKICAgaWQ9InN2ZzExNTIiCiAgIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIKICAgeG1sbnM6c3ZnPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyI+CiAgPGRlZnMKICAgICBpZD0iZGVmczExNDkiIC8+CiAgPGcKICAgICBpZD0ibGF5ZXIxIgogICAgIHRyYW5zZm9ybT0idHJhbnNsYXRlKC0zOS4xMTkzNDksLTExMy4yMDM5OCkiPgogICAgPHBhdGgKICAgICAgIGlkPSJwYXRoNDg5OCIKICAgICAgIHN0eWxlPSJmaWxsOiNmZmZmZmY7ZmlsbC1vcGFjaXR5OjE7c3Ryb2tlOm5vbmU7c3Ryb2tlLXdpZHRoOjcuOTM3O3N0cm9rZS1saW5lam9pbjpyb3VuZDtzdHJva2UtbWl0ZXJsaW1pdDo0O3N0cm9rZS1kYXNoYXJyYXk6bm9uZSIKICAgICAgIGQ9Im0gNDYuNTkzODI4LDExMy4yMDM5OCAtMy43MzcyNCw2LjQ3Mjk5IDcuNDc0NDc5LDEyLjk0NTk4IC03LjQ3NDQ3OSwxMi45NDY1IC0zLjczNzIzOSw2LjQ3Mjk5IDMuNzM3MjM5LDYuNDczNTEgaCA3LjQ3NDQ3OSBsIDcuNDc0NDc5LC0xMi45NDY1IDcuNDc0OTk2LDEyLjk0NjUgaCA3LjQ3NDQ3OSBsIDMuNzM3MjQsLTYuNDczNTEgLTMuNzM3MjQsLTYuNDcyOTkgLTcuNDc0NDc5LC0xMi45NDY1IC03LjQ3NDk5NiwtMTIuOTQ1OTggLTMuNzM3MjM5LC02LjQ3Mjk5IHoiIC8+CiAgPC9nPgo8L3N2Zz4K&labelColor=313244&logoColor=cdd6f4)](https://flake.parts/)
          [![Dendritic](https://img.shields.io/badge/dendritic-pattern-fab387?style=for-the-badge&logo=data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAADIAAAA5CAYAAAB0+HhyAAAAAXNSR0IB2cksfwAAAARnQU1BAACxjwv8YQUAAAAgY0hSTQAAeiYAAICEAAD6AAAAgOgAAHUwAADqYAAAOpgAABdwnLpRPAAAAAlwSFlzAAALEwAACxMBAJqcGAAAAbpJREFUaN7tWcGuwyAMW6L9/y/nXTZpr4PiJA6sqJwmrZQYjOOk8igcZmbv3yIilWvpY9L4BHVpINXjBnIDKRrP1arEUjZlgIiokr0GS9mo1GoFN0uKJUMBdkCt96J00wyt5DUYALLv0ch96O3kCgD0O+INqvdslK5ypApLJnsBjea25o1Ai4gIOvH4XARMdAOO81rPaEWOYCiXB8RpZkfoNtPuDwUnsusoOBa1kFg0ojozqYaqpLJywioAp5cdOZ2KU8kkXmEEiiY3RhLsvYObXQdSiUppZC312HAm3bL+7WuToi9F5rROpGotyfgi5qXP+jeJJi4mIM96PS8mTEsSzcrZ4s5V6s7KB+mafYsT2eaObKtal80jmeDOAjmjLHutbbzW3u63zNglTae7HkF2aGY7CFlbq0DM7rQoWov8WvPhGK9mi6mK5oKnf/CO/flr9Bm5jNb/ZmaK7soqkKhg6L/sCDbpop/XmL7sK+6M48wIAfMTRrdBN6MeiTar3Q06zy5lKTMyk8ipbPNVt6SsHXVnKvKWsncUokGBfCuD15HgWqAzAEsTG6OpsYRaK8cN5AZyRSAzXfIf7j4IjUJ5XtMAAAAASUVORK5CYII=&labelColor=313244&logoColor=cdd6f4)](https://github.com/mightyiam/dendritic)

          </div>
        '';

      parts.about =
        # markdown
        ''

          > **One dotfile to rule them all.**

          `dotfiles` on steroids, this repository contains my declarative NixOS and Home Manager-based Infrastructure as Code (IaC) for personal devices and home servers.

          Built on top of [flake-parts](https://flake.parts/), this setup manages system configurations, dotfiles, user secrets (via `agenix`), custom packages, and portable applications runnable anywhere via `nix run`.
        '';

      parts.minecraft = ''
        ## Minecraft survival

        Link hosts Finn's always-on Paper survival server behind Velocity, with
        pinned skins, MOTD, static BlueMap, shared PostgreSQL permissions, optional
        Discord bridging, voice chat and lifecycle telemetry. See
        [Minecraft operator notes](docs/games-minecraft.md) for setup, backups,
        limits and deferred vane/rollback work. The public map is
        [map.finnrut.is](https://map.finnrut.is); Dawarich now uses
        [dawarich.finnrut.is](https://dawarich.finnrut.is).
      '';

      parts.structure =
        # markdown
        ''

          ## Repository Structure

          - **[`flake.nix`](flake.nix)**: Static entrypoint. It loads the [Tack resolver](.tack/default.nix) and passes the resolved inputs to [`outputs.nix`](outputs.nix), which imports the flake-parts module tree.
          - **[`modules/`](modules/)**: Auto-discovered modules defining hosts, profiles, services, and their dependencies.
          - **`pkgs/`**: Custom packages and overrides.
          - **`docs/`**: Agent skills and internal documentation.

          ### Dependency pins

          When moving from `flake-file` to Tack, change the dependency declaration, not the module layout. Keep the same flake-parts function or attrset and put `tack.inputs` beside the existing configuration. For example, the pin and its consumer in [wrappers](modules/shell/wrappers.nix) belong in one function:

          ```nix
          { inputs, ... }:
          {
            tack.inputs.wrappers = {
              url = "git+https://github.com/BirdeeHub/nix-wrapper-modules.git";
              follows.nixpkgs = "nixpkgs";
            };
            imports = [ inputs.wrappers.flakeModules.wrappers ];
            perSystem = {
              wrappers.control_type = "build";
            };
          }
          ```

          If a file uses explicit `config`, put the declaration at `config.tack.inputs`, like [`config.tack.inputs.home-manager`](modules/configurations/home-manager.nix). Leave its arguments, `let` bindings, `imports`, and other definitions in place. No wrapper, filename suffix, central list, or sidecar is needed.

          The [pin collector](lib/inline-pins.nix) reads just the declarations so the manifest can be rendered without a dependency lock. Give each pin one owner and keep its name and fields independent of runtime module arguments such as `inputs`, `lib`, and `config`. The rest of the module can use those arguments as usual.

          The [declaration schema](lib/render-pins.nix) requires `url` and accepts `type`, `dir`, `submodules`, `group`, `follows`, `exclude_follow`, and `patches`. [Foot](modules/shell/terminal/foot.nix) uses `type = "fetch"` for theme files rather than flake outputs. The renderer adds exact-name global follows for `nixpkgs`, `flake-parts`, `flake-utils`, `flake-compat`, and `systems`. Use pin-local `follows` for other edges, and `exclude_follow` for pins whose upstream cache or rebuild cost depends on their own graph. A group selects pins to update together; it does not redirect upstream inputs.

          **Update from the repository root** with `just update-pins [NAME_OR_GROUP ...]`. The writer needs Nix, Git, Bash, and jq; a full update also needs access to the private inputs. No separate Tack installation is needed.

          - `just update-pins wrappers` updates one existing pin. Pass multiple pin or group names, e.g. `just update-pins catppuccin-foot hyprland-stack`. The writer rejects changes to lock entries outside the selection.
          - `just update-pins` updates all pins. Use the full update to add or remove names or to create a missing lock. A full update can move unrelated pins; review the whole diff.
          - `just update` also regenerates the Firefox add-on pins. `just update-flake` is a compatibility alias for `just update-pins`, not for `just update`.

          The [Justfile](Justfile) calls [the pin writer](lib/update-pins.sh). It renders [`.tack/pins.toml`](.tack/pins.toml) from the modules and runs stock Tack 2.0 from a separately pinned nixpkgs release. The result is the canonical [`.tack/pins.lock.json`](.tack/pins.lock.json). A revision bump with unchanged declarations needs only a lock change. Review the diff; commit changed pin files with their source rather than editing the manifest or lock by hand. Stage new source files before Git-backed flake evaluation.

          There is no root `flake.lock`. `nix flake update` and native input overrides do not manage these pins; `nix build`, `nix run`, and `nix develop` still consume the usual flake outputs.

          To check consistency without updating anything, `just update-pins --check` compares the rendered manifest to the checked-in copy and checks lock names and declared URLs. It does not fetch pins or test builds. The [Forgejo update workflow](modules/ci/forgejo.nix) uses the same writer for pin refreshes. Its update PR allows changes only to the Tack lock and generated Firefox add-ons; change declarations and their generated manifest together in a separate source change.

          ### Binary caches

          The [Link cache configuration](modules/nix/link-cache.nix) gives Link's Nix daemon a loopback primary (ncro v2.5.0 at `http://127.0.0.1:5052`). `impa`, `iot`, and `marin` use the same router through private nginx at `https://nix-cache.nyc.finnrut.is:5050`. All four prefer their primary (priority 10) to direct `https://cache.nixos.org` (priority 40). ncro checks Harmonia at `127.0.0.1:5051` first, then the public caches in [`config.caches`](modules/nixpkgs/substituters.nix).

          [GitHub-hosted CI](modules/ci.nix) uses the public caches independently of Link. The flake retains `extra-trusted-public-keys` but no longer sets `extra-substituters`. Unmanaged consumers must configure any additional cache URLs themselves; accepting public keys does not add substituters.

          Prebuild verification bypasses ncro through the Link-only `/harmonia/` prefix on the same HTTPS vhost. See the [Link cache runbook](docs/link-prebuild-pull.md) for the Link-first rollout and copy-only proof. Enabled configuration is not evidence of deployment or activation.
        '';

      parts.commands =
        let
          justfileLines = lib.splitString "\n" (builtins.readFile ../Justfile);

          # The parameter group deliberately excludes `:`, which is what keeps
          # recipe bodies and dependency lines out of the table.
          recipes =
            justfileLines
            |> map (
              line:
              let
                match = builtins.match "^([A-Za-z0-9_-]+)([[:space:]][^:]*)?:([[:space:]].*)?$" line;
              in
              if match == null then
                null
              else
                {
                  name = builtins.elemAt match 0;
                  params = builtins.elemAt match 1;
                }
            )
            |> lib.filter (recipe: recipe != null)
            |> lib.unique;

          commandDescriptions = {
            rebuild = "Local system rebuild (uses `nh os switch`).";
            deploy = "Rebuild and activate the local machine.";
            colmena-apply = "Deploy one host via Colmena. Host names are tags, so any node name works.";
            colmena-apply-servers = "Deploy every always-on server (`@server`) in one run.";
            colmena-apply-tag = "Deploy configurations to a specific Colmena tag.";
            colmena-build = "Build one host's closure locally without touching the machine.";
            colmena-dry = "Dry-activate on the target: report what would start, stop or restart.";
            colmena-diff = "Diff the target's running closure against a freshly built one via `nvd`.";
            deploy-services = "Fail-closed split-DNS and service publication deployment.";
            services-smoke = "Smoke-test published service routes from a given network context.";
            services-tofu = "Run the service publication OpenTofu workspace.";
            fastb = "Build checks with `nix-fast-build`.";
            hm-build = "Build a standalone Home Manager activation package locally.";
            hm-deploy = "Build, copy and activate a Home Manager closure over SSH.";
            iso = "Build the [recovery ISO](docs/recovery.md).";
            recovery-vm = "Boot the recovery ISO offline in QEMU and check a disposable disk.";
            recovery-release = "Build the recovery ISO and netboot files with checksums.";
            install = "Install NixOS onto a machine booted into the installer, via nixos-anywhere.";
            darwin-switch = "Activate a nix-darwin host. Run on the Mac itself.";
            darwin-perms = "Re-grant macOS Accessibility and Input Monitoring to the hotkey daemon.";
            darwin-bootstrap = "First-time nix-darwin activation on a fresh Mac.";
            debug = "Run rebuild with `--show-trace` for debugging.";
            update = "Update all Tack pins and regenerate Firefox add-on metadata.";
            update-flake = "Compatibility alias for `just update-pins`.";
            update-addons = "Regenerate Firefox addons metadata.";
            history = "Show system profile history.";
            gc = "Garbage collect and wipe old generations.";
          };

          # `<required>` / `[optional]`. A default value can itself contain
          # whitespace (`host=`hostname -s``), so fragments that do not open a
          # parameter name are dropped rather than split into bogus arguments.
          paramsDisplay =
            params:
            if params == null then
              ""
            else
              params
              |> builtins.split "[[:space:]]+"
              |> lib.filter lib.isString
              |> map (token: builtins.match "([A-Za-z_][A-Za-z0-9_-]*)(=.*)?" token)
              |> lib.filter (match: match != null)
              |> map (
                match:
                let
                  name = builtins.elemAt match 0;
                in
                if builtins.elemAt match 1 == null then " <${name}>" else " [${name}]"
              )
              |> lib.concatStrings;

          commandRows =
            recipes
            |> map (
              recipe:
              "| `just ${recipe.name}${paramsDisplay recipe.params}` | ${
                commandDescriptions.${recipe.name} or "See Justfile recipe."
              } |"
            );
        in
        (
          [
            ""
            "## Commands"
            ""
            "Run these recipes from the repository root. For pin and group selectors and the `just update-flake` alias, see [Dependency pins](#dependency-pins)."
            ""
            "| Command | Description |"
            "|---|---|"
          ]
          ++ commandRows
          ++ [
            ""
            "> `nix run .#generate-files` regenerates the `files.file` outputs, including this README and workflow files. Pre-commit runs the writer too. Review the whole diff; this is not the dependency pin writer."
          ]
        )
        |> lib.concatLines;

      parts.wrappers =
        let
          inherit (config.flake.meta.repo) owner name;
          repo = "${owner}/${name}";
          wrappers = config.flake.wrappers |> builtins.attrNames |> lib.naturalSort;

          wrapperLines = wrappers |> map (name: "- `${name}` — `nix run github:${repo}#${name}`");
        in
        (
          [
            ""
            "## Wrappers"
            ""
            "Portable applications exposed by this flake and runnable on any Nix-enabled system."
            ""
          ]
          ++ wrapperLines
        )
        |> lib.concatLines;

      parts.packages =
        let
          inherit (config.flake.meta.repo) owner name defaultBranch;
          repo = "${owner}/${name}";
          repoUrl = "https://github.com/${repo}";
          system = "x86_64-linux";
          packages = config.flake.packages.${system} or { };
          names = packages |> builtins.attrNames |> lib.naturalSort;

          # Recursively collect all .nix files under a directory (relative paths).
          collectNix =
            base:
            let
              go =
                sub:
                let
                  dir = base + "/${sub}";
                  entries = builtins.readDir dir;
                in
                lib.flatten (
                  lib.mapAttrsToList (
                    n: t:
                    let
                      rel = if sub == "" then n else "${sub}/${n}";
                    in
                    if t == "directory" then
                      go rel
                    else if t == "regular" && lib.hasSuffix ".nix" n then
                      [ rel ]
                    else
                      [ ]
                  ) entries
                );
            in
            go "";

          # Build { name -> "modules/path.nix" } by scanning module sources for
          # `packages.<name> =` and `wrappers.packages.<name> =` assignments.
          sourceMap =
            let
              # This module defines no packages; its documentation can match the source scan.
              moduleFiles = lib.filter (file: file != "readme.nix") (collectNix ../modules);
              # Quote regex meta-chars present in package names (just `-`, safe as-is in classes; we use literal match).
              # Match `packages.<name> =` or `wrappers.packages.<name> =`.
              dottedPattern =
                n:
                ".*(^|[^A-Za-z0-9_.-])(perSystem\\.)?(wrappers\\.)?packages\\.\"?${lib.escapeRegex n}\"?[[:space:]]*=.*";
              # Match a bare `<name> =` line (inside an attrset like `packages = { … }`).
              barePattern = n: "[[:space:]]*\"?${lib.escapeRegex n}\"?[[:space:]]*=.*";
              fileMatches =
                file: name:
                let
                  content = builtins.readFile (../modules + "/${file}");
                  lines = lib.splitString "\n" content;
                  hasDotted = lib.any (l: builtins.match (dottedPattern name) l != null) lines;
                  # Line-based to avoid std::regex stack overflow on large
                  # files (libstdc++'s engine recurses on backtracking; a
                  # whole-file `.*…packages…\{.*` blows the C stack on inputs
                  # like modules/iot/homeassistant.nix).
                  hasPackagesBlock = lib.any (
                    l: builtins.match ".*(^|[^A-Za-z0-9_.])packages[[:space:]]*=[[:space:]]*\\{.*" l != null
                  ) lines;
                  hasBare = lib.any (l: builtins.match (barePattern name) l != null) lines;
                in
                hasDotted || (hasPackagesBlock && hasBare);
              findFor =
                n:
                let
                  hits = lib.filter (f: fileMatches f n) moduleFiles;
                in
                if hits == [ ] then null else builtins.head hits;
            in
            lib.genAttrs names findFor;

          # Document package names without evaluating their derivations.
          packageDescriptions = {
            agent-run-long = "Run one command with a bounded lifetime and durable private log";
            anki-tools = "Build .apkg decks and push cards to a running Anki from a shared cards.json schema";
            asl-anki = "Generate Anki flashcards for ASL vocabulary from signasl.org";
            beets-plugins = "Music tagger and library organizer";
            caldera-headless = "Caldera Music headless Plex-compatible player";
            dawarich-home-assistant = "Dawarich integration for Home Assistant";
            foot = "Wayland terminal emulator";
            forgejo-check-status = "Report each flake check as its own Forgejo commit status from one nix-fast-build run";
            games-dashboard = "Private game server dashboard with packaged frontend";
            games-dashboard-dev = "Run the loopback dashboard skeleton with Python reload and Vite HMR";
            games-lazymc = "Remote wake-up daemon for minecraft servers";
            games-paper-survival = "Paper Minecraft server (Spigot fork)";
            games-velocity = "Minecraft server proxy";
            generate-files = "Generate all automatically generated files for this repository";
            grafana-alloy = "OpenTelemetry Collector distribution with programmable pipelines";
            hacs = "Home Assistant Community Store (HACS)";
            izotope = "iZotope RX audio repair toolkit";
            libretro-azahar = "Azahar Nintendo 3DS emulator libretro core";
            lichii = "Experimental Nintendo Switch and Switch 2 emulator";
            link-prebuild = "Prepare persistent verified Link closures and lease-promote the deploy ref";
            lossywav = "lossy encoder for WAV files";
            moondeck = "Helper to work with moonlight on a steamdeck";
            musepack = "Encoder for the musepack format";
            noctalia-shell = "Customizable Wayland desktop shell";
            plexamp-headless = "Headless Plexamp player";
            pragmata = "Condensed monospace font with programming ligatures";
            retroarch-bundle-generate = "Generate one client's RetroArch save-sync bundle from the Core policy";
            retroarch-config-diff = "Diff the generated RetroArch configuration against the live one, key by key, without printing credential values";
            retroarch-config-import = "Emit the live RetroArch settings as a secret-free Nix attrset for saveSync.retroarch.baseSettings";
            retroarch-config-scan = "Report which RetroArch settings hold credentials, by key name only, never printing a value";
            retroarch-config-snapshot = "Copy the live RetroArch configuration to a mode-0600 file in a private, timestamped directory outside Git and the Nix store";
            retroarch-credential-stage = "Decrypt exactly one client's WebDAV credential into a marked file under XDG_RUNTIME_DIR";
            retroarch-save-archive = "Archive and hash every file in the live RetroArch save tree before it is touched";
            retroarch-save-plan = "Ordered save-migration plan with every precondition checked against the live host";
            retroarch-save-seed = "Seed an empty WebDAV save authority from the selected tree and read every file back";
            retroarch-save-select = "Classify the live save tree and map core-name sorting onto content-directory sorting";
            retroarch-saves-blank-scan = "Find save files that read as a never-written cartridge: all 0x00, all 0xFF, or empty";
            retroarch-saves-export = "Export raw RetroArch saves for migration to a future replacement";
            retroarch-saves-inspect = "Compare RetroArch save candidates by size and hash only";
            retroarch-saves-preflight = "Assert the save subvolume and snapshot directory exist as declared";
            retroarch-saves-promote = "Deliberately reseed the live RetroArch save namespace from a candidate";
            retroarch-saves-quarantine = "Restore a RetroArch save snapshot into the quarantine namespace";
            retroarch-saves-secret-scan = "Reject save-sync artifacts with assignments to RetroArch credential keys, non-empty WebDAV passwords, or high-entropy tokens";
            retroarch-saves-snapshot-select = "Resolve the newest completed read-only RetroArch save snapshot";
            retroarch-saves-versions = "List retained RetroArch save versions, local snapshots and offsite";
            service-publication-deploy = "Run the full service publication deploy flow";
            service-publication-smoke = "Run service publication smoke probes";
            service-publication-tofu = "Run OpenTofu operations for service publication";
            service-publication-validate = "Run focused, provider-safe service publication validation";
            streamrip = "Download music from streaming services and transfer playlists";
            transparent-cursor-theme = "Transparent cursor theme for Cage/Wayland sessions";
          };

          describe =
            n:
            let
              desc = packageDescriptions.${n} or "";
            in
            if desc != "" then " — ${desc}" else "";

          link =
            n:
            let
              src = sourceMap.${n};
            in
            if src == null then "`${n}`" else "[`${n}`](${repoUrl}/blob/${defaultBranch}/modules/${src})";

          rows = names |> map (n: "- ${link n}${describe n} · `nix run github:${repo}#${n}`");
        in
        (
          [
            ""
            "## Packages"
            ""
            "<details>"
            "<summary>Packages exposed by this flake (${toString (builtins.length names)})</summary>"
            ""
          ]
          ++ rows
          ++ [
            ""
            "</details>"
          ]
        )
        |> lib.concatLines;

      parts.hosts =
        let
          rolePriority =
            sortRole:
            let
              normalized = if sortRole == null then "" else lib.toLower sortRole;
            in
            if normalized == "server" then
              "2"
            else if normalized == "desktop" then
              "0"
            else if normalized == "laptop" then
              "1"
            else if normalized == "mobile" then
              "3"
            else if normalized == "tablet" then
              "4"
            else
              "9";

          hostsMarkdown =
            config.hosts
            |> lib.mapAttrsToList (
              name: host:
              let
                vOrDash = value: if value == null then "-" else value;
                reportPath = ./${name}/facter.json;
                system =
                  if builtins.pathExists reportPath then (lib.importJSON reportPath).smbios.system or { } else { };
                hardwareLabel =
                  override: detected:
                  if override != null then
                    override
                  else if detected == "" then
                    "-"
                  else
                    vOrDash detected;
                manufacturer = hardwareLabel host.manufacturer (system.manufacturer or null);
                model = hardwareLabel host.model (system.product or null);
                displayRole =
                  if host.readmeRole != null then
                    host.readmeRole
                  else if host.roles == [ ] then
                    null
                  else
                    lib.toSentenceCase (builtins.head host.roles);
                sortRole = if host.roles == [ ] then null else builtins.head host.roles;
              in
              "${rolePriority sortRole}::| `${host.hostName}` | ${vOrDash host.description} | ${manufacturer} | ${model} | ${vOrDash displayRole} | ${vOrDash host.desktopWindowManager} | ${vOrDash host.notes} |"
            )
            |> lib.naturalSort
            |> map (row: builtins.substring 3 ((builtins.stringLength row) - 3) row)
            |> lib.concat [
              ""
              "## Hosts"
              ""
              "| Hostname | Description | Manufacturer | Model | Role | Desktop/WM | Notes |"
              "|----------|-------------|--------------|-------|------|------------|-------|"
            ]
            |> lib.concatLines
            |> (s: s + "\n");
        in
        hostsMarkdown;

      parts.dendritic =
        # markdown
        ''

          ## Dendritic Pattern

          This repository follows the [dendritic](https://github.com/mightyiam/dendritic) pattern with flake-parts modules auto-discovered from `modules/`.

        '';
    };

    perSystem = _: {
      files.file."README.md".text = lib.removeSuffix "\n" config.text.readme + "\n";

      treefmt.settings.global.excludes = [ "README.md" ];
    };
  };
}
