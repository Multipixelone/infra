# Agent traps

- Declare dependencies under `tack.inputs` alongside existing module config
  (or `config.tack.inputs` when using explicit `config`). Use `just update-pins` to
  regenerate `.tack/pins.toml` and update `.tack/pins.lock.json`. `flake.nix`
  is a static entrypoint. `lib/render-pins.nix` owns the exact-name
  `[all_follow]` rules; use per-pin `exclude_follow` for binary-cache or
  rebuild-sensitive pins.
- `README.md` is generated from `text.readme` contributions. Edit its Nix
  sources instead. `nix run .#generate-files` rewrites `files.file` outputs;
  pre-commit also runs this generator, so review its diffs.
- Stage new source files before evaluation or regeneration. Git-backed flakes
  exclude untracked files even when imports discover files automatically.
- Never run `nix build` without an explicit installable, and never run
  `nixos-rebuild`.
- For boot logs on any systemd host, run `sudo journalctl --list-boots` on the affected machine, then `sudo journalctl -b BOOT_ID -o short-monotonic > ~/boot-debug.log` (add `-k` for kernel-only logs); persistent journals live in `/var/log/journal` when enabled, but very early freezes may leave no saved log.
- Leave full checks to CI by default. If local long-running or full validation
  is needed, delegate each validation task to a background `@validator` and follow
  the inherited `agent-run-long` skill. Run it in the orchestrator foreground
  only when explicitly requested. If delegation is unavailable, report the
  limitation rather than silently running it there.
- `~/.ssh/colmena` is deliberately outside Nix and agenix. A rebuild restores
  SSH configuration, not this private key. Rotate it with overlapping public-key
  authorization until the new key works on every node.

## Local service names

Use `<service>.nyc.finnrut.is` for local service endpoints, independent of the
physical host (for example, `nix-cache.nyc.finnrut.is`). Keep host placement in
configuration, not client-facing service names. Naming does not grant public
exposure; preserve the service's existing network and access boundaries.

## CommuteCompass privacy boundary (authoritative)

- Never put personal origin values (home address or coordinates) in the public
  `infra` or `commutecop` Git repositories, including examples and documentation.
- Plaintext home address/coordinates are explicitly allowed in the private
  `/home/tunnel/Documents/Git/nix-secrets/commutecompass/config.toml` and the
  Nix store. This is the intentional existing `configFile` design; do not invent
  an encryption migration for non-credential config without a user request.
- API keys and tokens must remain encrypted in `tokens.age`, never tracked in
  plaintext. The non-credential config allowance does not extend to credentials.

## Grafana investigations

- When investigating a firing alert in this infrastructure, use Grafana to
  inspect the alert state and relevant metrics for the affected service and
  time range; inspect logs where relevant. Do this before presenting a diagnosis,
  and do not base conclusions solely on static configuration or assumptions.
  If Grafana access or required data is unavailable, state the limitation and
  clearly distinguish hypotheses from verified findings.
