{
  flake.aiConfig.linkEmbedding = {
    embeddingModel = "qwen3-embedding:4b";
    # Supervised preload only; `ollama pull` follows a mutable tag. The startup
    # and API health probes check the actual manifest digest in the local store.
    embeddingDigest = "df5bd2e3c74cd8d069d21dc038f1b359fcdc9458fce1c99bd43c9eb1518ff907";
    dimensions = "1536";
    ollamaUrl = "http://127.0.0.1:11434/v1";
  };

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
