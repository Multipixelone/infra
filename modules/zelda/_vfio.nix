# Disabled: import-tree skips names starting with `_`. Binds the RTX 4090 and
# its audio function to vfio-pci for the Windows VM. To restore it, rename this
# file and modules/virt/_vfio.nix, and disable modules/zelda/nvidia.nix, which
# needs the same GPU.
{
  configurations.nixos.zelda.module.boot = {
    kernelModules = [ "vfio-pci" ];
    kernelParams = [
      "intel_iommu=on"
      "iommu=pt"
    ];
    blacklistedKernelModules = [
      "nouveau"
      "nvidiafb"
      "nvidia"
      "nvidia-uvm"
      "nvidia-drm"
      "nvidia-modeset"
    ];
    extraModprobeConfig = ''
      options vfio-pci ids=10de:2757,10de:22bb
    '';
  };
}
