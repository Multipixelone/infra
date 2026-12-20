{ inputs, ... }:
{
  # These uncached plugins keep their locked nixpkgs so root bumps do not rebuild their Rust toolchains.
  tack.inputs = {
    zjstatus = {
      url = "github:Multipixelone/zjstatus/feature/inbox-attention-widget";
      group = "zellij-plugins";
      exclude_follow = [ "nixpkgs" ];
    };
    zjstatus-hints = {
      url = "github:Multipixelone/zjstatus-hints/nix-build";
      follows.rust-overlay = "monocle/rust-overlay";
      group = "zellij-plugins";
      exclude_follow = [ "nixpkgs" ];
    };
    monocle = {
      url = "github:Multipixelone/monocle/nix-build";
      group = "zellij-plugins";
      exclude_follow = [ "nixpkgs" ];
    };
    zsm = {
      url = "github:Multipixelone/zsm/nix-build";
      group = "zellij-plugins";
      exclude_follow = [ "nixpkgs" ];
    };
    room = {
      url = "github:Multipixelone/room/reduce-binary-size";
      group = "zellij-plugins";
      exclude_follow = [ "nixpkgs" ];
    };
  };
  flake.modules.homeManager.base =
    hmArgs@{
      pkgs,
      ...
    }:
    let
      zjstatus = inputs.zjstatus.packages.${pkgs.stdenv.hostPlatform.system}.default;
      today = hmArgs.config.programs.today.package;
      mkZellijToday = inputs.commutecompass.lib.mkZellijToday or null;
      hasTodayConstructor = builtins.isFunction mkZellijToday;
      todayEnabled = hmArgs.config.programs.today.zellij.enable && hasTodayConstructor;
      zellijToday = mkZellijToday {
        inherit pkgs today zjstatus;
        cacheHome = hmArgs.config.xdg.cacheHome;
      };
      zjstatusPlugin = if todayEnabled then zellijToday.plugin else zjstatus;
      monocle = inputs.monocle.packages.${pkgs.stdenv.hostPlatform.system}.default;
      zsm = inputs.zsm.packages.${pkgs.stdenv.hostPlatform.system}.default;
      zjstatus-hints = inputs.zjstatus-hints.packages.${pkgs.stdenv.hostPlatform.system}.default;
      room = inputs.room.packages.${pkgs.stdenv.hostPlatform.system}.default;
      inherit (hmArgs.config.lib.stylix) colors;
      zjstatus-conf = ''
        plugin location="zjstatus" {
            format_left   "{mode}{tabs} #[fg=#6C7086,italic]@{session} {notifications}"
            format_center ""
            format_right  "{attention}{pipe_zjstatus_hints}${hmArgs.lib.optionalString todayEnabled "{today}"}#[fg=#${colors.base05},bold]"
            format_space  ""
            format_hide_on_overlength "true"
            format_precedence "lrc"

            attention_format "#[fg=#${colors.base0A},bold]Inbox {count} "

            notification_format_unread           "#[fg=#89B4FA,blink,bold]!#[fg=#89B4FA] {message} "
            notification_format_no_notifications "#[fg=#494d64,dim]"
            notification_show_interval           "7"

            pipe_zjstatus_hints_format "#[bg=#cba6f7,fg=#1e1e2e,bold] {output} "
            ${hmArgs.lib.optionalString todayEnabled ''
              today_command "${zellijToday.adapter}/bin/zellij-today"
              today_format " {output} "
            ''}
            border_enabled  "false"
            border_char     "─"
            border_format   "#[fg=#6C7086]{char}"
            border_position "top"

            mode_normal        ""
            mode_locked        "#[fg=#${colors.base04}]#[bg=#${colors.base04},fg=#${colors.base02},bold]LOCKED #[fg=#${colors.base04}] "
            mode_resize        "#[fg=#${colors.base08}]#[bg=#${colors.base08},fg=#${colors.base02},bold]RESIZE#[fg=#${colors.base08}] "
            mode_pane          "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]PANE#[fg=#${colors.base0D}] "
            mode_tab           "#[fg=#${colors.base07}]#[bg=#${colors.base07},fg=#${colors.base02},bold]TAB#[fg=#${colors.base07}] "
            mode_scroll        "#[fg=#${colors.base0A}]#[bg=#${colors.base0A},fg=#${colors.base02},bold]SCROLL#[fg=#${colors.base0A}] "
            mode_enter_search  "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]ENT-SEARCH#[fg=#${colors.base0D}] "
            mode_search        "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]SEARCH#[fg=#${colors.base0D}] "
            mode_rename_tab    "#[fg=#${colors.base07}]#[bg=#${colors.base07},fg=#${colors.base02},bold]RENAME-TAB#[fg=#${colors.base07}] "
            mode_rename_pane   "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]RENAME-PANE#[fg=#${colors.base0D}] "
            mode_session       "#[fg=#${colors.base0E}]#[bg=#${colors.base0E},fg=#${colors.base02},bold]SESSION#[fg=#${colors.base0E}] "
            mode_move          "#[fg=#${colors.base0F}]#[bg=#${colors.base0F},fg=#${colors.base02},bold]MOVE#[fg=#${colors.base0F}] "
            mode_prompt        "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]PROMPT#[fg=#${colors.base0D}] "
            mode_tmux          "#[fg=#${colors.base09}]#[bg=#${colors.base09},fg=#${colors.base02},bold]TMUX#[fg=#${colors.base09}] "

            // formatting for inactive tabs
            tab_normal              "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{floating_indicator}#[fg=#${colors.base02},bold]"
            tab_normal_fullscreen   "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{fullscreen_indicator}#[fg=#${colors.base02},bold]"
            tab_normal_sync         "#[fg=#${colors.base0D}]#[bg=#${colors.base0D},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{sync_indicator}#[fg=#${colors.base02},bold]"

            // formatting for the current active tab
            tab_active              "#[fg=#${colors.base09}]#[bg=#${colors.base09},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{floating_indicator}#[fg=#${colors.base02},bold]"
            tab_active_fullscreen   "#[fg=#${colors.base09}]#[bg=#${colors.base09},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{fullscreen_indicator}#[fg=#${colors.base02},bold]"
            tab_active_sync         "#[fg=#${colors.base09}]#[bg=#${colors.base09},fg=#${colors.base02},bold]{index} #[bg=#${colors.base02},fg=#${colors.base05},bold] {name}{sync_indicator}#[fg=#${colors.base02},bold]"

            // separator between the tabs
            tab_separator           " "

            // indicators
            tab_sync_indicator       " "
            tab_fullscreen_indicator " 󰊓"
            tab_floating_indicator   " 󰹙"

            command_git_branch_command     "git rev-parse --abbrev-ref HEAD"
            command_git_branch_format      "#[fg=blue] {stdout} "
            command_git_branch_interval    "10"
            command_git_branch_rendermode  "static"

            datetime        "#[fg=#6C7086,bold] {format} "
            datetime_format "%A, %d %b %Y %H:%M"
            datetime_timezone "America/New_York"
          }
      '';
    in
    {
      assertions = [
        {
          assertion = !hmArgs.config.programs.today.zellij.enable || hasTodayConstructor;
          message = ''
            programs.today.zellij.enable requires inputs.commutecompass.lib.mkZellijToday.
            Leave the widget disabled with the old pin, or use a validated producer via a local Tack override.
          '';
        }
      ];

      programs.zellij = {
        inherit (hmArgs.config.home.shell) enableFishIntegration;
        enable = true;
      };

      # Sessions that have exited leave a resurrection entry behind forever;
      # zellij never expires them, so the list grows without bound (link had
      # accumulated 90 of them). Purging them is pure cache cleanup - nothing
      # running is touched, because `delete-all-sessions` only acts on entries
      # whose server is already gone.
      #
      # Live-but-detached sessions are NOT reaped by age: zellij has no
      # last-activity timestamp, so a detached multi-hour agent looks like an
      # abandoned shell. The one exception is the blank launcher a mosh login
      # leaves behind: no client attached, one tab, one terminal pane sitting
      # at a prompt in $HOME, and zellij's shell-integration state (OSC 133)
      # showing no command ever submitted (`command_state.last == null`).
      # Missing or failed metadata fails closed. Those are killed first, and
      # the purge below then drops their resurrection entries.
      #
      # Prevention is built in: on a fresh login, reconnect with the native
      # session manager (Ctrl o, w) before running anything. It closes the
      # launcher via switch_session_and_close_current. The zsm picker (Alt z)
      # does a plain switch and leaves the blank behind.
      systemd.user.services.zellij-prune-exited = {
        Unit.Description = "Kill untouched detached zellij sessions and purge exited ones";
        Service = {
          Type = "oneshot";
          # XDG_CACHE_HOME is redirected to ~/.local/cache (modules/xdg/mimeo.nix)
          # and a systemd user unit does not inherit the login shell's copy of
          # it. Without this zellij looks in ~/.cache, finds nothing, and the
          # timer silently succeeds while cleaning nothing.
          Environment = [ "XDG_CACHE_HOME=${hmArgs.config.xdg.cacheHome}" ];
          ExecStart = [
            (toString (
              pkgs.writeScript "zellij-prune-untouched" ''
                #!${pkgs.fish}/bin/fish
                set -l zellij ${hmArgs.config.programs.zellij.package}/bin/zellij
                for s in ($zellij list-sessions --short --no-formatting 2>/dev/null)
                    $zellij -s $s action list-panes -aj 2>/dev/null | ${pkgs.jq}/bin/jq -e --arg home ${hmArgs.config.home.homeDirectory} '
                      map(select(.is_plugin | not)) as $t
                      | ([.[].tab_id] | unique | length) == 1
                        and all(.[] | select(.is_plugin); .plugin_url | IN("zjstatus", "zjstatus-hints"))
                        and ($t | length) == 1
                        and ($t[0] | .terminal_command == null
                          and (.command_state | type) == "object"
                          and .command_state.reports_markers == true
                          and .command_state.phase == "Typing"
                          and (.command_state | has("last")) and .command_state.last == null
                          and .command_state.cwd.path == $home)
                    ' >/dev/null; or continue
                    # Checked last, right before the kill. A missing session still
                    # exits 0 but prints an error, so require exactly the header.
                    set -l clients ($zellij -s $s action list-clients 2>/dev/null); or continue
                    test (count $clients) -eq 1; and string match -q 'CLIENT_ID*' -- $clients[1]; or continue
                    echo "killing untouched session $s"
                    $zellij kill-session $s
                end
              ''
            ))
            "${hmArgs.config.programs.zellij.package}/bin/zellij delete-all-sessions --yes"
          ];
        };
      };
      systemd.user.timers.zellij-prune-exited = {
        Unit.Description = "Purge zellij's exited-session resurrection entries";
        Timer = {
          OnCalendar = "daily";
          Persistent = true;
          RandomizedDelaySec = "1h";
        };
        Install.WantedBy = [ "timers.target" ];
      };
      xdg.configFile = {
        "zellij/config.kdl".text = ''
          themes {
            catppuccin_mocha {
              fg "#${colors.base05}"
              bg "#${colors.base00}"
              black "#${colors.base00}"
              red "#${colors.base08}"
              green "#${colors.base0B}"
              yellow "#${colors.base0A}"
              blue "#${colors.base0D}"
              magenta "#${colors.base0E}"
              orange "#${colors.base09}"
              cyan "#${colors.base0C}"
              white "#${colors.base05}"
            }
          }
          // bg above must stay pinned to the exact hex foot uses as its
          // default background (modules/shell/terminal/foot.nix) - zellij
          // always paints an explicit per-cell background rather than
          // leaving cells unset, so foot's alpha-mode="matching" only sees
          // through it when the two hex values are identical.
          theme "catppuccin_mocha"
          default_shell "${pkgs.fish}/bin/fish"
          default_layout "zjstatus"
          pane_frames false
          // Default is 10000 lines *per pane*, and zellij stores every cell as
          // a styled struct rather than a byte - so an idle detached server
          // settles around half a gig, and a pane that has emitted very long
          // lines blows well past that (zellij-org/zellij#2104, still open).
          // With dozens of long-lived sessions that is tens of gigabytes of
          // RAM held by terminals nobody is looking at, which is what drove
          // link into the OOM killer. This is the only supported bound on it;
          // there is no idle-session cleanup in zellij to lean on instead.
          //
          // The cost is real: `Alt e` (EditScrollback) now reaches back 2000
          // lines instead of 10000. Raise it if that bites, but know that the
          // memory scales with it and with the number of panes.
          scroll_buffer_size 2000
          show_startup_tips false
          plugins {
              zjstatus location="file://${zjstatusPlugin}/bin/zjstatus.wasm"
              zjstatus-hints location="file://${zjstatus-hints}/bin/zjstatus-hints.wasm" {
                max_length 0
                overflow_str "..."
                pipe_name "zjstatus_hints"
                hide_in_base_mode false
            }
          }
          load_plugins {
            zjstatus-hints
          }
          keybinds {
            shared {
              bind "Ctrl Tab" { GoToNextTab; }
              bind "Ctrl Shift Tab" { GoToPreviousTab; }
              bind "Alt Enter" { NewPane "Right"; SwitchToMode "Normal"; }
              bind "Alt Shift Q" { CloseFocus; SwitchToMode "Normal"; }
              bind "Alt Shift Enter" { NewPane "Down"; SwitchToMode "Normal"; }
              bind "Alt m" {
                LaunchPlugin "file://${monocle}/bin/monocle.wasm" {
                  in_place true
                  kiosk true
                };
                SwitchToMode "Normal"
              }
              bind "Alt r" {
                LaunchOrFocusPlugin "file://${room}/lib/zellij/plugins/room.wasm" {
                  floating true
                  ignore_case true
                  quick_jump true
                };
                SwitchToMode "Normal"
              }
              bind "Alt z" {
                LaunchOrFocusPlugin "file://${zsm}/bin/zsm.wasm" {
                  floating true
                  move_to_focused_tab true
                  show_resurrectable_sessions true
                  session_seperator "-"
                  base_paths "/home/tunnel/Documents/Git|/volume1/Media"
                  default_layout "zjstatus"
                }
              }
            }
            shared_except "locked" {
              bind "Alt f" { ToggleFloatingPanes; SwitchToMode "Normal"; }
              bind "Alt Shift F" { TogglePaneEmbedOrFloating; SwitchToMode "Normal"; }
              bind "Alt e" { EditScrollback; SwitchToMode "Normal"; }
              bind "Alt h" { MoveFocus "Left"; }
              bind "Alt l" { MoveFocus "Right"; }
              bind "Alt j" { MoveFocus "Down"; }
              bind "Alt k" { MoveFocus "Up"; }
            }
          }
        '';
        "zellij/layouts/zjstatus.kdl".text = ''
          layout {
              default_tab_template {
                  pane size=2 borderless=true {
                    ${zjstatus-conf}
                  }
                  children
              }
          }
        '';
      };
    };
}
