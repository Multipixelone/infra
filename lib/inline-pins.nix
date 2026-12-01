let
  # Apply only to weak head normal form, with no runtime module evaluation.
  # Required named arguments are lazy thunks; optional arguments use defaults.
  # Plain `args: ...`/`_: ...` functions receive {}, as do empty arg patterns.
  declarations =
    path:
    let
      exported = import path;
      unavailable =
        name:
        throw "${toString path}: module argument '${name}' is unavailable during lockless Tack pin discovery; declare pins without runtime module arguments";
      module =
        if builtins.isFunction exported then
          let
            signature = builtins.functionArgs exported;
            required = builtins.filter (name: !signature.${name}) (builtins.attrNames signature);
            args = builtins.listToAttrs (
              map (name: {
                inherit name;
                value = unavailable name;
              }) required
            );
          in
          exported args
        else
          exported;
      direct = module.tack.inputs or { };
      configured = module.config.tack.inputs or { };
    in
    builtins.addErrorContext "while reading inline Tack declarations from ${toString path}" (
      if !builtins.isAttrs module then
        throw "${toString path}: expected a module attrset"
      else if !(builtins.isAttrs direct && builtins.isAttrs configured) then
        throw "${toString path}: tack.inputs must be a plain attribute set"
      else if builtins.intersectAttrs direct configured != { } then
        throw "${toString path}: duplicate Tack pins in tack.inputs and config.tack.inputs"
      else
        direct // configured
    );

  # Mirror import-tree's default directory discovery without depending on a pin.
  discover =
    dir:
    let
      entries = builtins.readDir dir;
    in
    builtins.concatMap (
      name:
      let
        path = dir + "/${name}";
      in
      if builtins.substring 0 1 name == "_" then
        [ ]
      else if entries.${name} == "directory" then
        discover path
      else if builtins.match ".*\\.nix" name != null then
        [ path ]
      else
        [ ]
    ) (builtins.attrNames entries);

  collect =
    { root }:
    let
      entries = builtins.concatMap (
        path:
        let
          inputs = declarations path;
        in
        map (name: {
          inherit name path;
          value =
            builtins.addErrorContext "while reading Tack pin '${name}' from ${toString path}"
              inputs.${name};
        }) (builtins.attrNames inputs)
      ) (discover root);
      owners = builtins.foldl' (
        acc: entry:
        if acc ? ${entry.name} then
          throw "Tack pin '${entry.name}' has more than one owner: ${
            toString acc.${entry.name}.path
          } and ${toString entry.path}"
        else
          acc // { ${entry.name} = entry; }
      ) { } entries;
    in
    builtins.mapAttrs (_: entry: entry.value) owners;
in
{
  inherit collect declarations discover;
}
