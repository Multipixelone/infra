{ inputs, lib, ... }:
let
  inherit (inputs) self;
  revision = self.rev or self.dirtyRev or "unknown";
  date = self.lastModifiedDate or null;
  sourceDate =
    if date == null then
      "unknown"
    else
      "${builtins.substring 0 4 date}-${builtins.substring 4 2 date}-${builtins.substring 6 2 date} UTC";

  # Copy only the Git flake source, never the resolved Tack inputs (notably
  # nix-secrets). This is an offline reference, not an evaluable checkout.
  snapshot = builtins.path {
    name = "recovery-source";
    path = self.outPath;
    filter =
      path: type:
      let
        name = baseNameOf path;
      in
      type != "symlink"
      && !builtins.elem name [
        ".git"
        ".ssh"
        ".gnupg"
        ".env"
        "facter.json"
        "nix-secrets"
        "secrets"
        "private"
        "id_rsa"
        "id_ed25519"
      ]
      && !lib.hasPrefix ".env." name
      && !lib.any (suffix: lib.hasSuffix suffix name) [
        ".age"
        ".key"
        ".pem"
        ".p12"
        ".pfx"
      ];
  };
in
{
  flake.modules.nixos.recoveryBundle =
    { pkgs, ... }:
    {
      environment.etc."nixos".source = snapshot;
      environment.etc."recovery/version".text = ''
        Revision: ${revision}
        Source date: ${sourceDate}
      '';

      environment.systemPackages = with pkgs; [
        glow
        nvme-cli
        smartmontools
        tcpdump
        restic
        rclone
      ];
    };
}
