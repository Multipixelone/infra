{ config, inputs, ... }:
let
  inherit (config.flake.aiConfig.linkEmbedding)
    embeddingModel
    embeddingDigest
    dimensions
    ollamaUrl
    ;
in
{
  tack.inputs.qmd = {
    url = "github:tobi/qmd";
    group = "ai-tooling";
  };
  flake.modules.homeManager.desktop = {
    imports = [
      inputs.qmd.homeModules.default
    ];
    programs.qmd = {
      enable = true;
    };
  };

  configurations.nixos.link.module.home-manager.users.tunnel =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      vault = "${config.home.homeDirectory}/Documents/commonplace";
      configDir = "${config.xdg.configHome}/qmd";
      cacheDir = "${config.xdg.cacheHome}/qmd";
      configFile = "${configDir}/index.yml";
      indexConfig = pkgs.writeText "qmd-index.yml" ''
        collections:
          obsidian:
            path: ${vault}
            pattern: "**/*.md"
            # Generated notes; Library/Readwise stays, its highlights are hand-picked.
            ignore:
              - "Home/**"
              - "System/**"
        models:
          embed: ${builtins.toJSON "${ollamaUrl}#${embeddingModel}"}
          embedOptions:
            dimensions: ${dimensions}
            revision: ${builtins.toJSON embeddingDigest}
          generate: hf:tobil/qmd-query-expansion-1.7B-gguf/qmd-query-expansion-1.7B-q4_k_m.gguf
          rerank: hf:ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf
      '';
      install = lib.getExe' pkgs.coreutils "install";
      upstreamQmd = inputs.qmd.packages.${pkgs.stdenv.hostPlatform.system}.default;
      qmd = lib.getExe config.programs.qmd.package;
      port = "8181";
      qmdUnit.ConditionPathIsDirectory = vault;
      qmdService = {
        Slice = "ai.slice";
        Environment = [
          "XDG_CONFIG_HOME=${config.xdg.configHome}"
          "XDG_CACHE_HOME=${config.xdg.cacheHome}"
        ];
        UMask = "0077";
      };
    in
    {
      programs.qmd.package =
        pkgs.runCommand "qmd-vulkan-${upstreamQmd.version}"
          {
            inherit (upstreamQmd) meta version;
          }
          ''
            mkdir -p "$out/bin"
            # Add the loader inside the upstream assignment; keep the gaming overlay out of headless inference.
            substitute ${lib.getExe upstreamQmd} "$out/bin/qmd" \
              --replace-fail 'export LD_LIBRARY_PATH=' 'unset MANGOHUD MANGOHUD_DLSYM; export LD_LIBRARY_PATH=${pkgs.vulkan-loader}/lib:'
            chmod +x "$out/bin/qmd"
          '';

      # QMD locks beside the resolved config target; a symlink into the store
      # cannot be used here. Install the managed config as a writable file.
      home.activation.installQmdConfig =
        lib.hm.dag.entryBetween [ "reloadSystemd" ] [ "writeBoundary" ]
          ''
            run ${install} -d -m 0700 -- ${
              lib.escapeShellArgs [
                configDir
                cacheDir
              ]
            }
            run ${install} -T -m 0600 -- ${indexConfig} ${lib.escapeShellArg configFile}
          '';

      mcp-servers.settings.servers.qmd = {
        type = "http";
        url = "http://127.0.0.1:${port}/mcp";
      };

      systemd.user = {
        services = {
          qmd-mcp = {
            Unit = qmdUnit // {
              Description = "QMD loopback MCP server";
              # MCP captures the model config when the process starts.
              X-Restart-Triggers = [ indexConfig ];
            };
            Service = qmdService // {
              ExecStart = "${qmd} mcp --http --host 127.0.0.1 --port ${port} --index index";
              Restart = "on-failure";
              RestartSec = "5s";
            };
            Install.WantedBy = [ "default.target" ];
          };
          qmd-update = {
            Unit = qmdUnit // {
              Description = "Refresh the QMD lexical index";
            };
            Service = qmdService // {
              Type = "oneshot";
              ExecStart = "${qmd} update --index index";
            };
          };
          qmd-embed = {
            Unit = qmdUnit // {
              Description = "Refresh missing QMD embeddings";
              # Only embedding pulls in and waits for update, not the reverse.
              Requires = [ "qmd-update.service" ];
              After = [ "qmd-update.service" ];
            };
            Service = qmdService // {
              Type = "oneshot";
              ExecStart = "${qmd} embed --index index";
            };
          };
        };
        timers = {
          qmd-update = {
            Unit.Description = "Refresh the QMD lexical index every five minutes";
            Timer = {
              OnStartupSec = "30s";
              OnCalendar = "*:0/5";
            };
            Install.WantedBy = [ "timers.target" ];
          };
          qmd-embed = {
            Unit.Description = "Refresh missing QMD embeddings hourly";
            Timer = {
              OnStartupSec = "2min";
              OnCalendar = "hourly";
            };
            Install.WantedBy = [ "timers.target" ];
          };
        };
      };
    };
}
