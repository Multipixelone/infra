{
  tack.inputs = {
    # All four upstream systems; the perSystem list below is infra-specific.
    systems = {
      url = "github:nix-systems/default";
      group = "nix-foundation";
    };
  };

  systems = [
    "x86_64-linux"
    "aarch64-linux"
    "aarch64-darwin"
  ];
}
