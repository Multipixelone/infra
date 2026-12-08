{
  lib,
  withSystem,
  ...
}:
{
  configurations.nixos.link.module =
    { pkgs, config, ... }:
    let
      moondeck = withSystem pkgs.stdenv.hostPlatform.system (psArgs: psArgs.config.packages.moondeck);
      sh = lib.getExe pkgs.bash;
      # Keep this named so $mod+1..10 cannot land here; stray windows (including Obsidian) were streamed.
      # Named workspaces lack a stable numeric ID; match by name/address instead.
      # Keep in sync with windowrules.nix's `name:gaming silent` rules and binds.nix's $mod+G.
      stream-ws = "gaming";
      steam = lib.getExe config.programs.steam.package + " --";
      # HDR re-enable: set `stream-monitor = "DP-1";` and reference it below in
      # place of the literal "SUNSHINE" headless output to capture the physical
      # HDR display directly.
      # pkgs-stable = inputs.nixpkgs-stable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
      # moondeck = pkgs.qt6.callPackage ../../pkgs/moondeck/default.nix {
      #   inherit (pkgs-stable) qt6;
      #   inherit (pkgs-stable) procps;
      # };
      # icon download and crop functions
      mk-icon =
        { icon-name }:
        pkgs.runCommand "${icon-name}-scaled.png" { }
          "${pkgs.imagemagick}/bin/convert -density 1200 -resize 500x -background none ${pkgs.papirus-icon-theme}/share/icons/Papirus-Dark/128x128/apps/${icon-name}.svg -gravity center -extent 600x800 $out";
      # download-image = {
      #   url,
      #   hash,
      # }: let
      #   image = pkgs.fetchurl {inherit url hash;};
      # in
      #   pkgs.runCommand "${lib.nameFromURL url "."}.png" {} ''${pkgs.imagemagick}/bin/convert ${image} -background none -gravity center -extent 600x800 $out'';
      # implementation from https://github.com/TophC7/dot.nix/blob/724e87bb986f4e722490b0b739b8cbf57f1d5fcc/home/global/common/gaming/gamescope.nix
      gamescope-env = ''
        # MangoHud's session-wide env vars (modules/gaming/mangohud.nix) hook
        # every Vulkan process, including gamescope's own internal compositor
        # device. That double-hook crashes gamescope at shutdown (SIGSEGV in
        # libMangoHud.so during gamescope's CVulkanDevice teardown). gamescope
        # ships its own --mangoapp overlay specifically to avoid this; unset
        # the global hook here and rely on --mangoapp (added in
        # gamescope-base-opts below) instead.
        set -e MANGOHUD
        set -e MANGOHUD_DLSYM
        # Gamescope enables its WSI layer for children by default. Preserve the
        # caller's DISABLE_GAMESCOPE_WSI=1 escape hatch for incompatible nested
        # apps (e.g. mpv/Moonlight with libplacebo, gamescope issue #2261).
        set -x AMD_VULKAN_ICD RADV
        set -x RADV_PERFTEST aco
        set -x SDL_VIDEODRIVER wayland
        set -x STEAM_FORCE_DESKTOPUI_SCALING 1
        set -x STEAM_GAMEPADUI 1
        set -x STEAM_GAMESCOPE_CLIENT 1
        set -x STEAM_GAMESCOPE_HDR_SUPPORTED 1
      '';
      gamescope-default-width = "3840";
      gamescope-default-height = "2160";
      gamescope-default-refresh = "240";
      gamescope-base-opts = [
        "--fade-out-duration"
        "200"
        "--xwayland-count"
        "2"
        "-f"
        "--expose-wayland"
        "--backend"
        "wayland"
        "--hdr-enabled"
        # HDR output depends on the host Hyprland monitor's HDR configuration;
        # the Wayland backend manages DXVK_HDR based on that output.
        "--hdr-sdr-content-nits"
        "203"
        "--immediate-flips"
        "--force-grab-cursor"
        "--hide-cursor-delay"
        "3000"
        "--mangoapp"
      ];
      gamescope-run = pkgs.writers.writeFishBin "gamescope-run" ''
        # Session Environment
        ${gamescope-env}

        # Stop at the child command; even wrapper-looking args belong to it.
        argparse -s 'x/extra-args=' -- $argv; or exit 1

        # The remaining arguments ($argv) are the command to be run
        if test (count $argv) -eq 0
          echo "Usage: gamescope-run [-x|--extra-args \"<options>\"] <command> [args...]"
          echo ""
          echo "Examples:"
          echo "  gamescope-run heroic"
          echo "  gamescope-run -x \"--fsr-upscaling-sharpness 5\" steam"
          echo "  GAMESCOPE_EXTRA_OPTS=\"--fsr\" gamescope-run steam (legacy)"
          exit 1
        end

        # Resolution: prefer Sunshine client env vars, fall back to defaults
        set -l gs_width ${gamescope-default-width}
        set -l gs_height ${gamescope-default-height}
        set -l gs_refresh ${gamescope-default-refresh}
        if set -q SUNSHINE_CLIENT_WIDTH
          set gs_width $SUNSHINE_CLIENT_WIDTH
        end
        if set -q SUNSHINE_CLIENT_HEIGHT
          set gs_height $SUNSHINE_CLIENT_HEIGHT
        end
        if set -q SUNSHINE_CLIENT_FPS
          set gs_refresh $SUNSHINE_CLIENT_FPS
        end

        # Combine base args with dynamic resolution
        set -l final_args ${lib.escapeShellArgs gamescope-base-opts} -w $gs_width -h $gs_height -r $gs_refresh

        # Tokenize -x and then the legacy env var, honoring quotes without shell expansion.
        set -l extra_args
        for options in $_flag_extra_args $GAMESCOPE_EXTRA_OPTS
          printf '%s\0' "$options" | read --null --tokenize --list extra_args; or exit 1
          set -a final_args $extra_args
        end

        # Execute gamescope with the final arguments and the command
        exec ${lib.getExe config.programs.gamescope.package} $final_args -- $argv
      '';
      stream-ipc-shell = ''
        stream_ipc() {
          timeout --kill-after=0.2s 1s hyprctl "$@"
        }
        stream_warn() {
          printf '%s\n' "$*" >&2
          ${lib.getExe' pkgs.util-linux "logger"} -t sunshine-workspace -- "$*" || :
        }
        stream_ok() {
          local reply status=0
          reply=$(stream_ipc "$@") || status=$?
          if (( status == 0 )) && [[ $reply == ok ]]; then
            return 0
          fi
          stream_warn "hyprctl $1: status=$status, reply=''${reply:-<empty>}"
          return 1
        }
      '';
      # Pin every operation to Sunshine's inherited compositor; never rediscover it.
      stream-session-shell = ''
        ${stream-ipc-shell}
        XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        export XDG_RUNTIME_DIR
        stream_instance_valid() {
          local signature=''${HYPRLAND_INSTANCE_SIGNATURE:-}
          [[ "$signature" =~ ^[[:alnum:]_-]+$ ]] &&
            [[ -d "$XDG_RUNTIME_DIR" && -O "$XDG_RUNTIME_DIR" ]] &&
            [[ -S "$XDG_RUNTIME_DIR/hypr/$signature/.socket.sock" && -O "$XDG_RUNTIME_DIR/hypr/$signature/.socket.sock" ]] &&
            timeout --kill-after=0.2s 0.5s hyprctl monitors -j >/dev/null 2>&1
        }
        stream_require_instance() {
          if ! stream_instance_valid; then
            stream_warn "Sunshine has no live inherited Hyprland instance with a current-user IPC socket"
            return 1
          fi
        }
      '';
      # Both prep and the detached launcher use the same Sunshine defaults and
      # validation. Only digit/decimal strings reach shell/Lua command assembly.
      stream-mode-shell = ''
        width=''${1:-''${SUNSHINE_CLIENT_WIDTH:-3840}}
        height=''${2:-''${SUNSHINE_CLIENT_HEIGHT:-2160}}
        refresh_rate=''${3:-''${SUNSHINE_CLIENT_FPS:-60}}
        if [[ ! "$width" =~ ^[0-9]+$ || ! "$height" =~ ^[0-9]+$ || ! "$refresh_rate" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
          echo "Invalid stream mode: ''${width}x''${height}@''${refresh_rate}" >&2
          exit 1
        fi
        # Strip leading zeroes so every numeric string is valid JSON as well as
        # safe Lua/shell input; keep fractional refresh rates intact.
        while [[ "$width" =~ ^0[0-9] ]]; do width=''${width#0}; done
        while [[ "$height" =~ ^0[0-9] ]]; do height=''${height#0}; done
        while [[ "$refresh_rate" =~ ^0[0-9] ]]; do refresh_rate=''${refresh_rate#0}; done
        if ! jq -en --argjson width "$width" --argjson height "$height" --argjson refresh "$refresh_rate" \
          '[$width, $height, $refresh] | all(. > 0 and (isinfinite | not))' >/dev/null; then
          echo "Stream dimensions and refresh rate must be positive finite numbers" >&2
          exit 1
        fi
      '';
      # Shared by prep, rollback, and undo. Fail closed on an unknown backend.
      stream-output-shell = ''
        stream_backend() {
          jq -ers '
            if length != 1 or (.[0] | type) != "array" then error("invalid monitor list")
            else .[0] |
              if any(.[]; type != "object" or (.name | type) != "string") then error("invalid monitor entry")
              else map(select(.name == "SUNSHINE")) |
                if length == 0 then "absent"
                elif length == 1 and .[0].hardwareDetails.backend == "headless" then "headless"
                else "non-headless"
                end
              end
            end'
        }
        stream_teardown() {
          if ! stream_instance_valid; then
            echo "Skipping SUNSHINE teardown: no live inherited compositor" >&2
            return 0
          fi
          local monitors backend deadline
          monitors=$(stream_ipc -j monitors all) || return 1
          backend=$(stream_backend <<<"$monitors") || return 1
          case "$backend" in
            absent) return 0 ;;
            headless) ;;
            *) stream_warn "Refusing to remove non-headless SUNSHINE"; return 1 ;;
          esac
          # Don't park gaming on DP-1: workspace.move carries focus and exposed it locally.
          # Output removal migrates workspaces without carrying their focus.
          stream_ok output remove SUNSHINE || :
          deadline=$((SECONDS + 3))
          while (( SECONDS < deadline )); do
            if monitors=$(stream_ipc -j monitors all) &&
               jq -e 'type == "array" and all(.[]; .name != "SUNSHINE")' <<<"$monitors" >/dev/null; then
              if jq -e 'any(.[]; .disabled == false and .activeWorkspace.address == "${stream-ws}")' <<<"$monitors" >/dev/null; then
                stream_warn "SUNSHINE removed, but gaming is active locally; not switching an unrelated workspace"
                return 1
              fi
              return 0
            fi
            sleep 0.2
          done
          stream_warn "Could not verify removal of the SUNSHINE headless output"
          return 1
        }
      '';
      prep =
        let
          packages = [
            pkgs.gawk
            pkgs.coreutils
            pkgs.procps
            pkgs.curl
            pkgs.jq
            config.programs.hyprland.package
          ];
          do-command = pkgs.writeShellApplication {
            name = "do-command";
            runtimeInputs = packages;

            text = ''
              ${stream-session-shell}
              ${stream-mode-shell}
              ${stream-output-shell}
              stream_require_instance || exit 1

              # Unlock PC for Steam Deck (opt-in).
              # pkill -USR1 hyprlock || true

              # Adopt a stale headless SUNSHINE if undo never ran; creating another
              # output can give it a different name that output_name won't match.
              if ! backend=$(stream_ipc -j monitors all | stream_backend); then
                stream_warn "Could not inventory monitors before SUNSHINE prep"
                exit 1
              fi
              case "$backend" in
                absent|headless) ;;
                *) stream_warn "Refusing to adopt non-headless SUNSHINE"; exit 1 ;;
              esac

              # Sunshine does not run this step's undo if prep fails. Arm rollback
              # only once we know we can create or adopt the headless output.
              stream_prep_exit() {
                local status=$?
                trap - EXIT
                if (( status != 0 )); then
                  stream_teardown || stream_warn "SUNSHINE rollback failed"
                fi
                exit "$status"
              }
              trap stream_prep_exit EXIT
              if [[ $backend == absent ]]; then
                stream_ok output create headless SUNSHINE
              fi

              # To retry HDR, add `cm = "hdr"` below. HDR on the headless output
              # segfaulted Hyprland 0.55's aquamarine backend (CHeadlessOutput::commit).
              # `hyprctl keyword` doesn't work with the Lua provider; use eval.
              stream_ok eval "hl.monitor({
                output = \"SUNSHINE\",
                disabled = false,
                mode = \"''${width}x''${height}@''${refresh_rate}\",
                position = \"0x1920\",
                scale = 1,
              })"

              # Wait for mode application: headless defaults to scale 2
              # (1920x1080 presents as 960x540 logical). Recheck after placement.
              stream_check_monitor() {
                stream_ipc -j monitors | jq -e \
                  --argjson w "$width" --argjson h "$height" --argjson r "$refresh_rate" \
                  --argjson placed "$1" '
                  any(.[]; .name == "SUNSHINE" and .hardwareDetails.backend == "headless"
                    and .disabled == false and .dpmsStatus == true and .mirrorOf == "none"
                    and .width == $w and .height == $h and .scale == 1
                    and (.refreshRate | type) == "number" and ((.refreshRate - $r) | fabs) < 0.5
                    and (if $placed then .focused and .activeWorkspace.address == "${stream-ws}"
                      and .specialWorkspace.address == "" else true end))' >/dev/null
              }
              deadline=$((SECONDS + 5))
              while ! stream_check_monitor false; do
                if (( SECONDS >= deadline )); then
                  stream_warn "Timed out applying SUNSHINE mode ''${width}x''${height}@''${refresh_rate} at scale 1"
                  exit 1
                fi
                sleep 0.25
              done

              # Create or move gaming on SUNSHINE before focusing the output.
              stream_ok eval '
                local m = assert(hl.get_monitor("SUNSHINE"), "SUNSHINE disappeared")
                assert(m.hardware_details.backend == "headless" and m.enabled
                       and not m.is_mirror, "unexpected SUNSHINE output")
                assert(not m.active_special_workspace, "special workspace visible on SUNSHINE")
                m:set_workspace("name:${stream-ws}")
                assert(m.active_workspace and m.active_workspace.addressable_name == "${stream-ws}",
                       "gaming did not become active on SUNSHINE")
                hl.dispatch(hl.dsp.focus({monitor = m}))
              '
              if ! stream_check_monitor true; then
                stream_warn "SUNSHINE lost its mode, focus, or dedicated workspace before launch"
                exit 1
              fi
              trap - EXIT
            '';
          };
          undo-command = pkgs.writeShellApplication {
            name = "undo-command";
            runtimeInputs = packages;

            text = ''
              ${stream-session-shell}
              ${stream-output-shell}
              # Missing/restarted compositor or absent SUNSHINE is harmless.
              stream_teardown
            '';
          };
        in
        {
          do = "${sh} -c \"${lib.getExe do-command}\"";
          undo = "${sh} -c \"${lib.getExe undo-command}\"";
        };
      steam-kill =
        let
          kill-script = pkgs.writeShellApplication {
            name = "steam-kill";
            runtimeInputs = [
              pkgs.procps
              pkgs.coreutils
            ];
            text = ''
              # Exact current-user matching must not kill this steam-kill wrapper
              # (or another user's Steam). No match is harmless under `set -e`.
              uid=$(id -u)
              pkill -x -u "$uid" steam || true

              # pkill only sends SIGTERM; Steam takes seconds to actually exit.
              # Without this wait, reconnecting straight away launches a second
              # gamescope+Steam against the still-dying instance, which lands you
              # in "Steam is already running" contention and a black stream.
              for _ in $(seq 1 40); do
                pgrep -x -u "$uid" steam >/dev/null || break
                sleep 0.25
              done
              if pgrep -x -u "$uid" steam >/dev/null; then
                echo "Warning: Steam is still running after the 10s SIGTERM wait; reconnect may contend with it" >&2
              fi
            '';
          };
        in
        {
          do = "";
          undo = "${sh} -c \"${lib.getExe kill-script}\"";
        };
      # Sunshine needs the launcher to exit within 5s to treat it as detached.
      # Gamescope maps in ~12s, so Hyprland's worker polls instead; polling in
      # the launcher previously ended the session and fired steam-kill mid-startup.
      bigpicture-launch =
        let
          # -steamdeck/-steampal opt into steamdeck_stable, a separate install.
          # Switching clients forced a reinstall each time, interrupted by steam-kill.
          steam-gamescope = "${lib.getExe gamescope-run} -x -e ${lib.getExe config.programs.steam.package} -steamos3 -gamepadui";
          stream-gamescope = pkgs.writeShellApplication {
            name = "sunshine-gamescope";
            runtimeInputs = [
              pkgs.coreutils
              config.programs.hyprland.package
            ];
            text = ''
              ${stream-ipc-shell}
              # Use the launching compositor's IPC environment; never look up another instance.
              # The exec chain preserves this PID through to the gamescope toplevel.
              pid=$$
              (
                deadline=$((SECONDS + 20))
                while (( SECONDS < deadline )); do
                  kill -0 "$pid" 2>/dev/null || exit 0
                  status=0
                  ready=$(stream_ipc repl "
                    local w = hl.get_window('pid:$pid')
                    return w ~= nil and w.class == 'gamescope' and not w.hidden
                  ") || status=$?
                  if (( status != 0 )) || [[ $ready != true && $ready != false ]]; then
                    stream_warn "Readiness IPC failed for gamescope launch PID $pid: status=$status, reply=''${ready:-<empty>}"
                    exit 0
                  fi
                  if [[ $ready == false ]]; then sleep 0.25; continue; fi
                  # Let gamescope's own -f take effect before the fallback.
                  sleep 0.5
                  stream_ok eval "
                    local m = assert(hl.get_monitor('SUNSHINE'), 'stream output gone')
                    local ws = assert(hl.get_workspace('name:${stream-ws}'), 'gaming gone')
                    assert(m.hardware_details.backend == 'headless' and m.enabled
                           and not m.is_mirror and not m.active_special_workspace
                           and ws.monitor == m and m.active_workspace == ws,
                           'stream workspace no longer presented')
                    local w = assert(hl.get_window('pid:$pid'), 'stream gamescope gone')
                    assert(w.class == 'gamescope' and not w.hidden, 'unexpected stream window')
                    if w.workspace ~= ws then
                      hl.dispatch(hl.dsp.window.move({window = w, workspace = ws, follow = false}))
                    end
                    assert(w.workspace == ws and w.monitor == m, 'gamescope still off-stream')
                    if w.fullscreen == 0 then
                      hl.dispatch(hl.dsp.window.fullscreen_state({window = w, internal = 2, client = -1}))
                    end
                  "
                  exit $?
                done
                stream_warn "No mapped gamescope for the stream launch PID within 20 seconds"
              ) &
              exec ${steam-gamescope}
            '';
          };
        in
        pkgs.writeShellApplication {
          name = "bigpicture-launch";
          runtimeInputs = [
            pkgs.jq
            pkgs.coreutils
            config.programs.hyprland.package
          ];
          text = ''
            ${stream-session-shell}
            ${stream-mode-shell}
            stream_require_instance || exit 1

            # Pin the worker to the same compositor and forward validated client mode values.
            stream_ok dispatch "hl.dsp.exec_cmd(
              'exec ${pkgs.coreutils}/bin/env HYPRLAND_INSTANCE_SIGNATURE=$HYPRLAND_INSTANCE_SIGNATURE SUNSHINE_CLIENT_WIDTH=$width SUNSHINE_CLIENT_HEIGHT=$height SUNSHINE_CLIENT_FPS=$refresh_rate ${lib.getExe stream-gamescope}',
              {workspace = 'name:${stream-ws}'})"
          '';
        };
      hypr-dispatch = pkgs.writeShellApplication {
        name = "sunshine-hypr-dispatch";
        runtimeInputs = [
          pkgs.coreutils
          config.programs.hyprland.package
        ];
        text = ''
          ${stream-session-shell}
          stream_require_instance || exit 1
          stream_ok dispatch "$1"
        '';
      };
      # Dispatch takes a Lua expression; exec_cmd's second argument holds exec rules.
      hypr-exec =
        cmd: "${lib.getExe hypr-dispatch} \"hl.dsp.exec_cmd('${cmd}', {workspace = 'name:${stream-ws}'})\"";
    in
    {
      environment.systemPackages = [
        gamescope-run
      ];
      # allow emulating ds5 controller
      boot.kernelModules = [ "uhid" ];
      # These MUST land before systemd's 73-seat-late.rules, which is what
      # actually runs the `uaccess` builtin that grants the seat user an ACL
      # (73-seat-late.rules:16 — `TAG=="uaccess" ... RUN{builtin}+="uaccess"`).
      # `services.udev.extraRules` writes to 99-local.rules, i.e. *after* 73, so
      # the tag was recorded and then silently never acted on: /dev/uhid stayed
      # 0600 root:root and the DS5 pad was dead in every single session
      # ("Gamepad ds5 is disabled due to Permission denied"). /dev/uinput
      # appeared to work only because Steam's own 60-steam-input.rules tags it
      # independently at priority 60. Shipping these as a package puts them at
      # 70, before the uaccess pass.
      services.udev.packages = [
        (pkgs.writeTextFile {
          name = "sunshine-input-udev-rules";
          destination = "/lib/udev/rules.d/70-sunshine-input.rules";
          text = ''
            KERNEL=="uinput", SUBSYSTEM=="misc", OPTIONS+="static_node=uinput", TAG+="uaccess"

            # Allows Sunshine to access /dev/uhid
            KERNEL=="uhid", TAG+="uaccess"

            # Joypads. Match keys are comma-separated; the PS5 line previously
            # separated KERNEL/ATTRS/MODE with bare spaces.
            KERNEL=="hidraw*", ATTRS{name}=="Sunshine PS5 (virtual) pad", MODE="0660", TAG+="uaccess"
            SUBSYSTEMS=="input", ATTRS{name}=="Sunshine X-Box One (virtual) pad", MODE="0660", TAG+="uaccess"
            SUBSYSTEMS=="input", ATTRS{name}=="Sunshine gamepad (virtual) motion sensors", MODE="0660", TAG+="uaccess"
            SUBSYSTEMS=="input", ATTRS{name}=="Sunshine Nintendo (virtual) pad", MODE="0660", TAG+="uaccess"
          '';
        })
      ];
      # nixpkgs' sunshine module only exposes `capSysAdmin`, so CAP_SYS_NICE has
      # to be bolted onto the wrapper it already defines. Without it, every
      # capture init logs "EGL: context priority set to HIGH but CAP_SYS_NICE
      # capability is missing" and the encoder falls back to default GPU
      # priority — it then contends with the game for the GPU exactly when the
      # game is saturating it, which is felt as stream stutter under load.
      # (Worth an upstream option: `capSysNice`, or folding it into capSysAdmin.)
      security.wrappers.sunshine.capabilities = lib.mkForce "cap_sys_admin,cap_sys_nice+p";

      # nixpkgs' sunshine module still sets the obsolete avahi.publish options,
      # whose warnings abort evaluation under abort-on-warn. Null them and set
      # the equivalent settings directly until the module is migrated.
      services.avahi = {
        publish = {
          enable = lib.mkForce null;
          userServices = lib.mkForce null;
        };
        settings.publish = {
          disable-publishing = false;
          disable-user-service-publishing = false;
          publish-addresses = true;
        };
      };

      services.sunshine = {
        enable = true;
        package = pkgs.sunshine.override {
          boost = pkgs.boost187;
        };
        capSysAdmin = true;
        openFirewall = true;
        settings = {
          channels = 2;
          # HDR re-enable: target physical DP-1 instead of the headless SUNSHINE
          # output by setting `output_name = "DP-1";` and `capture = "kms";` (KMS
          # is required to capture HDR metadata; wlr loses it).
          #
          # MUST be the output NAME, not an index. Selection happens in
          # video.cpp's refresh_displays(), which matches this string against the
          # display-name list; on a miss it silently leaves the index at 0 and
          # streams the first output. wlgrab itself does have a numeric-index
          # fallback, but it never sees this value — it is handed an
          # already-resolved name — so an index here can never reach it. A number
          # therefore streams DP-1 (your desktop) while the game launches unseen
          # on the headless output: you hear Steam, but the client shows the
          # desktop, with no warning logged anywhere.
          output_name = "SUNSHINE";
          gamepad = "ds5";
          capture = "wlr";
          # allow guide press with back button after 2000 milliseconds
          back_button_timeout = 2000;
          # decrease fec percentage because I am not dropping many packets
          fec_percentage = "12";
          av1_mode = "3";
          hevc_mode = "3";
        };
        applications = {
          env = {
            PATH = "$(PATH)";
          };
          apps = [
            {
              name = "Desktop";
              prep-cmd = [ prep ];
              image-path = mk-icon { icon-name = "cinnamon-virtual-keyboard"; };
            }
            {
              name = "Prism Launcher";
              prep-cmd = [ prep ];
              cmd = hypr-exec "prismlauncher";
              image-path = pkgs.runCommand "prismlauncher.png" { } ''
                ${pkgs.imagemagick}/bin/convert -density 1200 -resize 500x -background none ${pkgs.prismlauncher}/share/icons/hicolor/scalable/apps/org.prismlauncher.PrismLauncher.svg -gravity center -extent 600x800 $out
              '';
            }
            {
              name = "Steam (Big Picture Fallback)";
              cmd = hypr-exec "${steam} -gamepadui";
              prep-cmd = [
                prep
                steam-kill
              ];
              image-path = mk-icon { icon-name = "steamvr"; };
            }
            {
              name = "Steam (Regular UI)";
              cmd = hypr-exec "${steam}";
              prep-cmd = [
                prep
                steam-kill
              ];
              image-path = mk-icon { icon-name = "steam"; };
            }
            {
              name = "Steam (Big Picture)";
              # args poached from https://gitlab.com/evlaV/jupiter-PKGBUILD/-/blob/master/gamescope/steam-launcher?ref_type=heads
              # The worker corrects placement and fullscreen for this launch PID.
              cmd = lib.getExe bigpicture-launch;
              prep-cmd = [
                prep
                steam-kill
              ];
              image-path = mk-icon { icon-name = "steamlink"; };
            }
            {
              name = "MoonDeckStream";
              cmd = "${moondeck}/bin/MoonDeckStream";
              # cmd = "${self.packages.${pkgs.stdenv.hostPlatform.system}.moondeck}/bin/MoonDeckStream";
              prep-cmd = [ prep ];
              image-path = mk-icon { icon-name = "moonlight"; };
              # Sunshine's key is `auto-detach`; the old `auto-detatch` spelling
              # was silently ignored, so MoonDeckStream was still being treated as
              # detachable.
              auto-detach = false;
            }
          ];
        };
      };
    };
}
