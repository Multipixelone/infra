{
  nixpkgs.config.allowUnfreePackages = [
    "nvidia-x11"
    "nvidia-settings"
    "nvidia-persistenced"
  ];
  configurations.nixos.zelda.module = {
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.nvidia = {
      open = true;
      modesetting.enable = true;
      nvidiaSettings = true;
      dynamicBoost.enable = true;
      powerManagement = {
        enable = true;
        # Let the dGPU power down when nothing is using it.
        finegrained = true;
      };
      # The iGPU drives the desktop; run games with `nvidia-offload`.
      prime = {
        offload = {
          enable = true;
          enableOffloadCmd = true;
        };
        intelBusId = "PCI:0@0:2:0";
        nvidiaBusId = "PCI:1@0:0:0";
      };
    };
  };
}
