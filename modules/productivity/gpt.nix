{ inputs, ... }:
{
  flake.modules = {
    nixos.base = {
    };

    homeManager = {
      base =
        hmArgs@{ lib, pkgs, ... }:
        let
          # wrap secret into tgpt
          tgpt-wrapped = pkgs.writeShellScriptBin "tgpt" ''
            export AI_PROVIDER="openai"
            export OPENAI_MODEL="''${OPENAI_MODEL:-gpt-5-nano}"
            export OPENAI_API_KEY=$(cat ${hmArgs.config.age.secrets."openai".path})
            ${lib.getExe pkgs.tgpt} "$@"
          '';
        in
        {
          age = {
            secrets = {
              "openai" = {
                file = "${inputs.secrets}/ai/openai.age";
              };
            };
          };
          home.packages = [
            tgpt-wrapped
          ];
        };
      gui = _: {
      };
    };
  };
}
