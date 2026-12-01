{ inputs, ... }:
{
  tack.inputs.qmd = {
    url = "github:tobi/qmd";
    group = "ai-tooling";
  };
  flake.modules.homeManager.base = {
    imports = [
      inputs.qmd.homeModules.default
    ];
    programs.qmd = {
      enable = true;
    };
  };
}
