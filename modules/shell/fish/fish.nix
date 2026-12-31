{ config, ... }:
let
  # Autoload standalone helpers in either profile; tools for secrets, archives,
  # media and development are available only with the full base profile.
  functionFiles =
    lib:
    let
      standalone = [
        "coln"
        "editsym"
        "pushd"
        "row"
        "systemctl"
        "trim-right"
        "word-count"
      ];
      files = lib.filter (lib.hasSuffix ".fish") (builtins.attrNames (builtins.readDir ./functions));
      groups = lib.partition (name: builtins.elem (lib.removeSuffix ".fish" name) standalone) files;
      install =
        names:
        lib.listToAttrs (
          map (name: lib.nameValuePair "fish/functions/${name}" { source = ./functions + "/${name}"; }) names
        );
    in
    {
      shell = install groups.right;
      base = install groups.wrong;
    };
in
{
  flake.modules = {
    nixos.interactive =
      { pkgs, ... }:
      {
        programs.fish.enable = true;
        programs.command-not-found.enable = false;
        users.defaultUserShell = pkgs.fish;
      };
    # nix-darwin's fish module generates /etc/fish/ which sources the nix-daemon
    # profile and puts the system + per-user nix profiles on PATH. Without it, a
    # fish login shell can't find HM-installed tools (zellij, atuin, fzf, grc, …).
    darwin.base = {
      programs.fish.enable = true;
    };
    homeManager.shell =
      {
        pkgs,
        lib,
        ...
      }:
      let
        inherit (lib) getExe getExe';
        fzf-config = ''
          set -x FZF_DEFAULT_OPTS "--preview='bat {} --color=always'"
          set -x SKIM_DEFAULT_COMMAND "rg --files || fd || find ."
          set -gx __done_notification_command "__done_notify_zellij \"\$title \$message\""
          set -gx __done_allow_nongraphical 1
          set -g __done_exclude '^lazygit' '^hx'
        '';
      in
      {
        home.shell.enableFishIntegration = true;
        xdg.configFile = (functionFiles lib).shell;
        # allow apps like uwsm to read HM vars, and drop into fish for
        # interactive shells on non-NixOS hosts (e.g. Synology DSM) where
        # the system-level bashrc doesn't already exec fish for us.
        programs.bash = {
          enable = true;
          initExtra = ''
            # Source the nix-daemon profile on non-NixOS hosts (no-op on NixOS)
            if [ -e /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh ]; then
              . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh
            fi

            # Fix $SHELL on non-NixOS hosts where it may point to /bin/sh
            export SHELL=${lib.getExe pkgs.fish}

            # Drop into fish for interactive shells
            case $- in
              *i*)
                if [ -z "$IN_NIX_SHELL" ] && [ -z "$BASH_EXECUTION_STRING" ] \
                   && command -v ${lib.getExe pkgs.fish} >/dev/null 2>&1; then
                  shopt -q login_shell && LOGIN_OPTION='--login' || LOGIN_OPTION=""
                  exec ${lib.getExe pkgs.fish} $LOGIN_OPTION
                fi
                ;;
            esac
          '';
        };
        programs.fish = {
          enable = true;
          shellAbbrs =
            let
              bat-args = command: args: command + (" | bat " + args);
            in
            {
              c = "clear";
              h = bat-args "history" "-l fish";
              lsabbrs = bat-args "abbr" "-l fish";
              mx = "chmod +x";
              lg = "lazygit";
              nsp = "nix-shell -p";
              nb = "nix build";
              nr = "nix run";
            };
          shellAliases = {
            fzf = "fzf --preview 'bat --color=always --style=numbers --line-range=:500 {}'";
            mkdir = "mkdir -pv";
            tree = "eza -s type -a -T -I '.git|node_modules|.next'";
            ping = getExe pkgs.prettyping;
            public-ip = getExe' pkgs.dnsutils "dig" + " +short myip.opendns.com @resolver1.opendns.com";

            # Confirm before overwriting something.
            cp = getExe pkgs.xcp;
            rm = getExe pkgs.gomi;
            mv = "mv --interactive";
            ln = "ln --interactive";
          };
          shellInit = ''
            set fish_greeting # Disable greeting
          ''
          + fzf-config;
          interactiveShellInit = ''
            # set $EDITOR in fish
            set -gx EDITOR hx
            set -gx VISUAL hx

            if test "$TERM" != "dumb"
              ${getExe pkgs.zellij} setup --generate-completion fish | source
            end
            if status is-interactive; and type -q zellij
                function __helix_zellij_mode --argument-names mode
                    # Wait for the mode change so a quick hx exit can't overtake the lock.
                    ${getExe' pkgs.coreutils "timeout"} --kill-after=1s 2s zellij action switch-mode $mode </dev/null >/dev/null 2>&1
                end

                function zellij_tab_name_update_pre --on-event fish_preexec
                    set -q ZELLIJ; or return
                    printf '%s\n' "$argv[1]" | read --local --array --tokenize words
                    set -l process_name $words[1]
                    if test -n "$process_name"; and test "$process_name" != z
                        command zellij action rename-tab $process_name >/dev/null 2>&1 &
                    end
                    if test "$process_name" = hx
                        __helix_zellij_mode locked
                    end
                end

                function zellij_tab_name_update_post --on-event fish_postexec
                    set -q ZELLIJ; or return
                    printf '%s\n' "$argv[1]" | read --local --array --tokenize words
                    switch "$words[1]"
                        case hx
                            __helix_zellij_mode normal
                        case z
                            command zellij action rename-tab (prompt_pwd) >/dev/null 2>&1 &
                    end
                end
            end
          '';
          functions = {
            __done_notify_zellij = ''
              set -q ZELLIJ; or return 0
              ${getExe' pkgs.coreutils "timeout"} --kill-after=1s 5s ${getExe pkgs.zellij} pipe "zjstatus::notify::$argv[1]" </dev/null >/dev/null 2>&1 &
              disown $last_pid
            '';
          };
          plugins = [
            {
              name = "fish-eza";
              src = pkgs.fetchFromGitHub {
                owner = "plttn";
                repo = "fish-eza";
                rev = "36f57936ba3e921334ee313b25c3988258fb9771";
                sha256 = "sha256-f/JmwxOnLHq/FXIxI424AfOavlmv5/Ep5D2JEm0jFPE=";
              };
            }
          ]
          ++ (map
            (name: {
              inherit name;
              inherit (pkgs.fishPlugins.${name}) src;
            })
            [
              "fzf-fish"
              "done"
              "pisces"
              "puffer"
              "humantime-fish"
            ]
          );
        };
      };
    homeManager.base =
      { pkgs, lib, ... }:
      let
        inherit (lib) getExe getExe';
        # Wayland clipboard-history (cliphist + wl-clipboard) is Linux-only;
        # macOS has no equivalent clipboard manager, so the `clip` alias is
        # simply absent there.
        clipboardAliases = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          clip = "${getExe pkgs.cliphist} list | fzf | ${getExe pkgs.cliphist} decode | ${getExe' pkgs.wl-clipboard "wl-copy"}";
        };
        comma-confirm = pkgs.writeShellScript "fish-comma-confirm" ''
          # Fish has already submitted the line. Reserve Gum's three rows
          # (question, gap, buttons) before saving the cursor, so scrolling at
          # the bottom doesn't leave the saved cursor on the wrong row.
          printf '\r\n\r\n\033[2A\0337'
          # Restore the first row, erase only the reserved area, then return
          # to where Fish expects the command's output to start.
          trap 'printf "\0338\r\033[2K\033[1B\033[2K\033[1B\033[2K\0338\033[?25h"' EXIT
          trap 'exit 130' INT
          trap 'exit 143' TERM
          trap 'exit 129' HUP
          ${getExe pkgs.gum} confirm --no-show-help \
            --padding='0 0' --selected.background=2 \
            --selected.padding='0 1' --unselected.padding='0 1' "$1" >/dev/null
        '';
      in
      {
        home.packages = [ pkgs.grc ];
        xdg.configFile = (functionFiles lib).base;
        programs.fish = {
          shellAbbrs = {
            nixlg = "cd $PROJECTS_DIR/${config.flake.meta.repo.name} && lazygit";
            fetch = "nix run nixpkgs#nitch";
            upset = "nix run github:Multipixelone/upset";
            hypr-log = "tail -f /run/user/1000/hypr/$(find /run/user/1000/hypr/ -mindepth 1 -printf '%P\n' -prune)/hyprland.log";
            # TODO Split this into commands based on hostname
            pw-get = "pactl load-module module-null-sink media.class=Audio/Sink sink_name=music channel_map=stereo && pactl load-module module-native-protocol-tcp port=4656 listen=192.168.6.6";
            pw-send = "pactl load-module module-tunnel-sink server=tcp:192.168.6.6:4656";
            kh = "khinsider";
          };
          shellAliases = clipboardAliases;
          interactiveShellInit = ''
            # A dropped ssh-agent forwarding socket leaves SSH_AUTH_SOCK
            # pointing at nothing; ssh then blocks forever on a passphrase
            # prompt (e.g. nix flake fetches of nix-secrets). Fall back to the
            # systemd user ssh-agent socket (services.ssh-agent).
            if set -q SSH_AUTH_SOCK; and not test -S $SSH_AUTH_SOCK; and test -S "$XDG_RUNTIME_DIR/ssh-agent"
                set -gx SSH_AUTH_SOCK "$XDG_RUNTIME_DIR/ssh-agent"
            end
            set -gx NIXPKGS_ALLOW_UNFREE 1
            set -gx NIXPKGS_ALLOW_INSECURE 1
            # OpenClaw is installed via npm --prefix "$HOME/.npm-global".
            fish_add_path --global --move $HOME/.npm-global/bin
            ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
              # macOS exposes /opt/homebrew/bin via /etc/paths.d + path_helper,
              # but fish doesn't run path_helper, so brew CLIs are invisible
              # here. Add it once — covers every (non-keg-only) brew formula.
              fish_add_path --global /opt/homebrew/bin /opt/homebrew/sbin
              # Homebrew's python@3.13 is keg-only: it only links the versioned
              # `python3.13` onto PATH, not bare `python`/`python3`/`pip`. Its
              # libexec/bin holds those unversioned symlinks, so add it here.
              fish_add_path --global /opt/homebrew/opt/python@3.13/libexec/bin
            ''}
          '';
          functions = {
            __onefetch_on_pwd_change = {
              # body = "__onefetch_on_pwd_change --on-variable PWD";
              onVariable = "PWD";
              body = ''
                if test -d ./.git
                  ${getExe pkgs.onefetch} --no-art
                end
              '';
            };
            # Missing commands are offered to comma from the Enter binding below,
            # before execution, so the original line keeps its status/pipestatus
            # semantics and history entry. Keep the fallback handler thin: it also
            # shadows the HM nix-index event handler so a miss isn't looked up twice.
            fish_command_not_found = ''
              __fish_default_command_not_found_handler $argv
            '';
            fish_user_key_bindings = ''
              # Clean up even when Fish couldn't invoke the temporary function
              # (for example, a failed redirection or argument expansion).
              function __comma_clear_pending --on-event fish_postexec --on-event fish_posterror --on-event fish_cancel --on-event fish_prompt
                set -eg __comma_enter_line
                if set -q __comma_pending
                  # A hook may have redefined the name; erase only our wrapper.
                  if test "$(functions -- "$__comma_pending")" = "$__comma_pending_definition"
                    functions --erase -- "$__comma_pending"
                  end
                  set -eg __comma_pending __comma_pending_definition
                end
              end
              function __comma_confirm_submitted --on-event fish_preexec
                __comma_execute $argv
              end
              bind enter __comma_submit
            '';
            __comma_submit = ''
              set -eg __comma_enter_line
              set -l line "$(commandline -b)"
              # Mark only a plain, complete command at the prompt, not pager
              # or history acceptance. Always let Fish submit the actual line.
              if not status is-interactive-read
                and not commandline --paging-mode
                and not commandline --search-mode
                and commandline --is-valid
                and not string match -qr '\n|\\\\$' -- "$line"
                and test (commandline -C) -eq (string length -- "$line")
                and test "$(commandline -j)" = "$line"
                set -g __comma_enter_line "$line"
              end
              commandline -f execute
              # Execute may expand an abbreviation or insert a continuation
              # instead of submitting the marked line.
              if set -q __comma_enter_line; and test "$(commandline -b)" != "$line"
                set -eg __comma_enter_line
              end
            '';
            __comma_execute = {
              description = "Offer comma after Fish submits an eligible command line";
              body = ''
                # Consume the marker before doing anything that could trigger
                # another event. Skip if execute expanded an abbreviation.
                set -q __comma_enter_line; or return
                set -l line "$__comma_enter_line"
                set -eg __comma_enter_line
                test "$argv[1]" = "$line"; and command -q comma; or return

                printf '%s\n' "$line" | read -al --tokenize-raw words
                set -l cmd $words[1]
                # Literal command names only: no quotes, variables, globs,
                # assignments or paths; skip anything fish can already run,
                # abbreviations, and implicit-cd directories. Pipes are fine,
                # but ; && || & introduce other jobs. Don't arm the wrapper
                # for command substitutions, which run before the first stage.
                if not string match -qr '^[A-Za-z0-9_][A-Za-z0-9_.+-]*$' -- "$cmd"
                  or string match -q '*(*' -- "$line"
                  or contains -- ';' $words
                  or contains -- '&&' $words
                  or contains -- '||' $words
                  or contains -- '&' $words
                  or contains -- "$cmd" _ and argparse begin break builtin case command continue else end eval exec for function if not or read return set status string switch test time while
                  or type -q -- "$cmd"
                  or abbr -q -- "$cmd"
                  or test -d "$cmd"
                  return
                end

                # Same wrapped comma (with the nix-index database) that runs it.
                # Output: a header line, then "- attr.output" per candidate;
                # status 1 means no match.
                set -l found (command comma --print-packages -- "$cmd" 2>/dev/null); or return
                set -l candidates (string replace -rf '^- ' "" -- $found)
                set -q candidates[1]; or return

                # Approval is per command *and* candidate set, so a changed
                # resolution prompts again instead of silently running something else.
                set -l key "$cmd="(string join , -- $candidates)
                if not contains -- "$key" $__comma_approved
                  test "$TERM" != dumb; and test "$LINES" -ge 4; and test "$COLUMNS" -ge 16; or return
                  # Keep Gum's question on one row, leaving space for its
                  # margin. At narrow widths the typed command is just above it.
                  set -l width (math "$COLUMNS - 2")
                  set -l package "$candidates[1]"
                  if set -q candidates[2]
                    set package (count $candidates)" packages"
                  end
                  set -l question "comma: $cmd ($package)?"
                  if test (string length -- "$question") -gt $width
                    set -l label (string shorten -m (math "$width - 8") -- "$package")
                    set question "comma: $label?"
                  end
                  ${comma-confirm} "$question" </dev/tty >/dev/tty 2>&1; or return
                  set -ga __comma_approved "$key"
                end

                # Fish has rendered and recorded the original command. Supply
                # just its missing first stage before Fish evaluates the job.
                type -q -- "$cmd"; and return
                function $cmd --inherit-variable cmd
                  __comma_clear_pending
                  command comma -- "$cmd" $argv
                end
                and begin
                  set -g __comma_pending_definition "$(functions -- "$cmd")"
                  set -g __comma_pending "$cmd"
                end
              '';
            };
          };
          plugins = lib.mkAfter [
            {
              name = "grc";
              inherit (pkgs.fishPlugins.grc) src;
            }
          ];
        };
      };
  };
}
