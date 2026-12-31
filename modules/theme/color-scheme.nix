{ inputs, lib, ... }:
let
  base16Scheme = "${inputs.tinted-schemes}/base16/catppuccin-mocha.yaml";
  polyModule.stylix = lib.mkDefault {
    inherit base16Scheme;
    polarity = "dark";
  };
in
{
  tack.inputs = {
    tinted-schemes = {
      url = "github:tinted-theming/schemes";
      type = "fetch";
      group = "look-and-feel";
    };
  };
  flake.modules = {
    nixos.base = polyModule;
    # Read just the pinned scheme's hex palette without importing Stylix into shell.
    homeManager.shell = {
      lib.shellColors = builtins.listToAttrs (
        lib.concatMap (
          line:
          let
            match = builtins.match ''[[:space:]]*(base0[0-9A-F]):[[:space:]]*"#([[:xdigit:]]{6})".*'' line;
          in
          lib.optional (match != null) (lib.nameValuePair (builtins.head match) (builtins.elemAt match 1))
        ) (lib.splitString "\n" (builtins.readFile base16Scheme))
      );
    };
    homeManager.base = polyModule;
    nixOnDroid.base = polyModule;
    # https://github.com/danth/stylix/pull/415#issuecomment-2832398958
    #nixvim.base = polyModule;
  };
}
