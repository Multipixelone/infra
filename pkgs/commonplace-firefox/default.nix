{
  python3,
  runCommand,
}:
let
  release = builtins.fromJSON (builtins.readFile ./release.json);
  validRelease =
    builtins.isAttrs release
    &&
      builtins.attrNames release == [
        "sha256"
        "version"
      ]
    && builtins.isString release.version
    && builtins.match "[0-9][A-Za-z0-9._+-]*" release.version != null
    && builtins.isString release.sha256
    && builtins.match "sha256-[A-Za-z0-9+/]{43}=" release.sha256 != null;

  inherit (release) version sha256;
  addonId = "commonplace-today@finnrut.is";
  filename = "commonplace-today-${version}.xpi";
  xpiDirectory = "share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}";
  xpiPath = "${xpiDirectory}/${addonId}.xpi";
in
if release == null then
  null
else
  assert
    validRelease
    || throw "Commonplace Firefox release.json must be null or contain version and a SHA-256 SRI hash (sha256).";
  assert
    ((builtins.readDir ./.).${filename} or null) == "regular"
    || throw "Commonplace Firefox release artifact is missing or not a regular file: pkgs/commonplace-firefox/${filename}";
  runCommand "commonplace-today-${version}"
    {
      inherit version sha256 addonId;
      src = ./. + "/${filename}";
      strictDeps = true;
      nativeBuildInputs = [ python3 ];
      passthru = { inherit addonId xpiPath; };
      meta.description = "Mozilla-signed Commonplace Today Firefox extension";
    }
    ''
      python3 -I ${./check-xpi.py} "$src" "$sha256" "$version" "$addonId"
      mkdir -p "$out/${xpiDirectory}"
      install -m644 "$src" "$out/${xpiPath}"
    ''
