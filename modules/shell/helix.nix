{
  lib,
  inputs,
  withSystem,
  ...
}:
let
  preferences =
    pkgs:
    let
      zellij-args = ":sh zellij run -c -f -x 10%% -y 10%% --width 80%% --height 80%% --";
    in
    {
      themes = {
        catppuccin = builtins.readFile "${inputs.catppuccin-helix}/themes/default/catppuccin_mocha.toml";
      };
      settings = {
        theme = "catppuccin";
        editor = {
          line-number = "relative";
          auto-format = true;
          completion-trigger-len = 1;
          completion-replace = true;
          bufferline = "multiple";
          rainbow-brackets = true;
          color-modes = true;
          true-color = true; # fix colors over ssh
          cursorline = true;
          popup-border = "all";
          trim-trailing-whitespace = true;
          indent-guides.render = true;
          indent-heuristic = "tree-sitter";
          soft-wrap = {
            enable = true;
            wrap-indicator = "↩ ";
          };
          auto-save = {
            focus-lost = true;
          };
          lsp = {
            display-inlay-hints = true;
            display-progress-messages = true;
            auto-document-highlight = true;
          };
          end-of-line-diagnostics = "hint";
          inline-diagnostics = {
            cursor-line = "error";
            prefix-len = 1;
            max-wrap = 20;
          };
          gutters = [
            "diagnostics"
            "line-numbers"
            "spacer"
            "diff"
          ];
          statusline = {
            separator = "";
            left = [
              "mode"
              "separator"
              "file-name"
              "file-modification-indicator"
              "read-only-indicator"
              "spinner"
            ];
            right = [
              "diagnostics"
              "workspace-diagnostics"
              "version-control"
              "register"
              "file-encoding"
              "file-type"
              "selections"
              "position"
            ];
            mode = {
              normal = "";
              insert = "I";
              select = "S";
            };
          };
          whitespace.characters = {
            newline = "↴";
            tab = "⇥";
          };
          cursor-shape = {
            insert = "bar";
            normal = "block";
            select = "underline";
          };
        };
        keys = {
          normal = {
            # ctrl + s to save
            C-s = ":write";
            # clipboard commands
            C-v = [
              "paste_clipboard_after"
              "collapse_selection"
            ];
            # tree-sitter selection
            C-h = "select_prev_sibling";
            C-j = "shrink_selection";
            C-k = "expand_selection";
            C-l = "select_next_sibling";
            # selection command
            V = [
              "select_mode"
              "extend_to_line_bounds"
            ];
            space = {
              l.g = [
                "${zellij-args} ${lib.getExe pkgs.lazygit}"
                ":reload"
              ];
              n.r = [
                "${zellij-args} nix run"
                ":reload"
              ];
              n.s = [
                "${zellij-args} fish"
                ":reload"
              ];
            };
          };
        };
      };
    };
in
{
  caches = [
    {
      url = "https://helix.cachix.org";
      key = "helix.cachix.org-1:ejp9KQpR1FBI2onstMQ34yogDm4OgU2ru6lIwPvuCVs=";
    }
  ];
  tack.inputs = {
    helix = {
      url = "github:spion/helix/textDocument/inlineCompletion";
      group = "editor-tooling";
      exclude_follow = [ "*" ];
    };
    catppuccin-helix = {
      url = "github:catppuccin/helix";
      type = "fetch";
      group = "editor-tooling";
    };
    uwu-colors = {
      url = "github:q60/uwu_colors";
      group = "editor-tooling";
      follows.nixpkgs = "nixpkgs";
    };
  };
  perSystem.wrappers.packages.helix = true;
  flake.wrappers.helix =
    { pkgs, wlib, ... }:
    let
      # Drop once nixpkgs stops pinning the insecure pnpm 11.27.0 for Vue.
      vue-language-server =
        (pkgs.vue-language-server.override { pnpm_11_27_0 = pkgs.pnpm_11; }).overrideAttrs
          (old: {
            # pnpm 11.29 validates workspace links during prune. Keep packages in place.
            # https://github.com/NixOS/nixpkgs/pull/607459
            preInstall = lib.concatStringsSep "\n" (
              lib.filter (line: !lib.hasInfix "packages.dontpruneme" line) (lib.splitString "\n" old.preInstall)
            );
          });
    in
    {
      imports = [ wlib.wrapperModules.helix ];
      package = inputs.helix.packages.${pkgs.stdenv.hostPlatform.system}.default;
      inherit (preferences pkgs) themes settings;
      languages =
        let
          prettier = {
            command = lib.getExe pkgs.prettier;
            args = [
              "--stdin-filepath"
              "%{buffer_name}"
            ];
          };
          tomlFormatter = pkgs.writeShellApplication {
            name = "helix-toml-format";
            runtimeInputs = [
              pkgs.taplo
              pkgs.toml-sort
            ];
            text = ''
              taplo format - | toml-sort
            '';
          };
        in
        {
          language-server = {
            tinymist = {
              command = "tinymist";
              config = {
                exportPdf = "onType";
                formatterMode = "typstyle";
                formatterPrintWidth = 80;
                preview.background = {
                  enabled = true;
                  args = [
                    "--data-plane-host=127.0.0.1:0" # 0: pick a random port
                    "--invert-colors=never"
                    "--open"
                  ];
                };
              };
            };
            taplo = {
              command = lib.getExe pkgs.taplo;
              args = [
                "lsp"
                "stdio"
              ];
            };
            nixd = {
              command = lib.getExe pkgs.nixd;
              args = [ "--inlay-hints=true" ];
              config = {
                formatting.command = [ (lib.getExe pkgs.nixfmt) ];
                nixpkgs.expr = "import <nixpkgs> {}";
                options = {
                  nixos.expr = "(builtins.getFlake \"/etc/nixos\").nixosConfigurations.default.options";
                  home-manager.expr = "(builtins.getFlake \"/etc/nixos\").homeConfigurations.default.options";
                };
              };
            };
            basedpyright.command = "${pkgs.basedpyright}/bin/basedpyright-langserver";
            ruff = {
              command = lib.getExe pkgs.ruff;
              args = [ "server" ];
            };
            fish-lsp = {
              command = lib.getExe pkgs.fish-lsp;
              args = [ "start" ];
            };
            astro-ls = {
              command = "${pkgs.astro-language-server}/bin/astro-ls";
              args = [ "--stdio" ];
            };
            typescript-language-server = {
              command = lib.getExe pkgs.typescript-language-server;
              args = [ "--stdio" ];
              config = {
                typescript-language-server.source = {
                  addMissingImports.ts = true;
                  fixAll.ts = true;
                  organizeImports.ts = true;
                  removeUnusedImports.ts = true;
                  sortImports.ts = true;
                };
                plugins = [
                  {
                    name = "@vue/typescript-plugin";
                    location = "${vue-language-server}/lib/language-tools/packages/language-server";
                    languages = [ "vue" ];
                  }
                ];
              };
            };
            uwu-colors = {
              command = "${inputs.uwu-colors.packages.${pkgs.stdenv.hostPlatform.system}.default}/bin/uwu_colors";
            };
            vscode-css-language-server = {
              command = "${pkgs.vscode-langservers-extracted}/bin/vscode-css-language-server";
              args = [ "--stdio" ];
              config = {
                provideFormatter = true;
                css.validate.enable = true;
                scss.validate.enable = true;
              };
            };
            vscode-json-language-server = {
              command = "${pkgs.vscode-langservers-extracted}/bin/vscode-json-language-server";
              args = [ "--stdio" ];
            };
            yaml-language-server = {
              command = "${pkgs.yaml-language-server}/bin/yaml-language-server";
              args = [ "--stdio" ];
              config.yaml = {
                schemaStore.enable = true;
                format.enable = true;
                validate = true;
                completion = true;
                hover = true;
                schemas.kubernetes = [
                  "*.k8s.yaml"
                  "kustomization.yaml"
                  "**/values.yaml"
                  "helm/*.yaml"
                ];
              };
            };
            texlab = {
              command = "texlab";
              config.texlab = {
                chktex = {
                  onOpenAndSave = true;
                  onEdit = true;
                };
                build = {
                  onSave = true;
                  forwardSearchAfter = true;
                  executable = "latexrun";
                  args = [ "%f" ];
                };
                forwardSearch = {
                  executable = "zathura";
                  args = [
                    "%p"
                    "--synctex-forward"
                    "%l:1:%f"
                  ];
                };
              };
            };
          };
          language = [
            {
              name = "nix";
              language-servers = [ "nixd" ];
              formatter.command = lib.getExe pkgs.nixfmt;
              auto-format = true;
            }
            {
              name = "yaml";
              auto-format = true;
              formatter = prettier;
              language-servers = [ "yaml-language-server" ];
            }
            {
              name = "fish";
              language-servers = [ "fish-lsp" ];
            }
            {
              name = "markdown";
              language-servers = [
                "marksman"
                "markdown-oxide"
              ];
              formatter = prettier;
              auto-format = true;
            }
            {
              name = "python";
              auto-format = true;
              language-servers = [
                "basedpyright"
                {
                  name = "ruff";
                  except-features = [ "hover" ];
                }
              ];
            }
            {
              name = "latex";
              file-types = [ "tex" ];
              language-servers = [ "texlab" ];
              text-width = 120;
            }
            {
              name = "typst";
              formatter.command = lib.getExe pkgs.typstyle;
              auto-format = true;
              language-servers = [ "tinymist" ];
            }
            {
              name = "toml";
              auto-format = true;
              formatter.command = lib.getExe tomlFormatter;
              language-servers = [ "taplo" ];
            }
            {
              name = "css";
              formatter = prettier;
              auto-format = true;
              language-servers = [
                "vscode-css-language-server"
                "uwu-colors"
              ];
            }
            {
              name = "html";
              formatter = prettier;
              auto-format = true;
              language-servers = [ "vscode-html-language-server" ];
            }
            {
              name = "javascript";
              auto-format = true;
              file-types = [
                "js"
                "jsx"
                "mjs"
              ];
              language-servers = [
                "typescript-language-server"
              ];
              formatter = prettier;
            }
            {
              name = "json";
              auto-format = true;
              language-servers = [ "vscode-json-language-server" ];
              formatter = prettier;
            }
            {
              name = "astro";
              auto-format = true;
              formatter = prettier;
              language-servers = [ "astro-ls" ];
            }
          ];
        };
    };
  nixpkgs.config.allowUnfreePackages = [ "replace" ];
  flake.modules = {
    homeManager.shell =
      { config, pkgs, ... }:
      {
        options.programs.helix.useDevelopmentWrapper = lib.mkEnableOption "the preconfigured Helix development wrapper";
        config.programs.helix = lib.mkMerge [
          {
            enable = true;
            defaultEditor = true;
          }
          # The wrapper already supplies its own config and theme files.
          (lib.mkIf (!config.programs.helix.useDevelopmentWrapper) (
            lib.recursiveUpdate (preferences pkgs) { settings.editor.lsp.enable = false; }
          ))
        ];
      };
    homeManager.base =
      {
        pkgs,
        lib,
        ...
      }:
      let
        packages =
          (with pkgs; [
            marksman
            prettier
            markdown-oxide
          ])
          # helix uses wl-clipboard on Wayland; on macOS it uses pbcopy/pbpaste.
          ++ lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.wl-clipboard ];
      in
      {
        home.packages = packages;
        age.secrets = {
          "copilot" = {
            file = "${inputs.secrets}/github/copilot.age";
          };
        };
        # mimeApps is Linux-only (HM asserts platform); base also feeds darwin.
        xdg.mimeApps.defaultApplications = lib.mkIf pkgs.stdenv.hostPlatform.isLinux (
          lib.genAttrs [
            "text/plain"
            "text/markdown"
            "text/x-python"
            "text/x-nix"
            "text/x-shellscript"
            "text/rust"
            "text/x-csrc"
            "text/x-chdr"
            "text/x-c++src"
            "text/x-lua"
            "text/x-log"
            "application/yaml"
            "application/toml"
          ] (_: [ "Helix.desktop" ])
        );
        programs.helix = {
          useDevelopmentWrapper = true;
          package = withSystem pkgs.stdenv.hostPlatform.system (psArgs: psArgs.config.packages.helix);
        };
      };
  };
}
