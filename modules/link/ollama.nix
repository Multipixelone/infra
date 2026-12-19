{
  configurations.nixos.link.module =
    { pkgs, ... }:
    {
      systemd.slices.ai = {
        description = "Interactive system AI services";
        sliceConfig = {
          CPUWeight = 100;
          IOWeight = 100;
        };
      };
      systemd.services.ollama.serviceConfig.Slice = "ai.slice";

      services.ollama = {
        enable = true;
        package = pkgs.ollama-rocm;
        loadModels = [
          # "deepseek-r1:7b-qwen-distill-q4_K_MA"
          # "llama2-uncensored"
        ];
      };
    };
}
