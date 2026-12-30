{
  config,
  inputs,
  lib,
  ...
}:
let
  cfg = config.linkCache;
  ci = import ../../lib/ci.nix { inherit lib; };
  clients = ci.prebuild.hosts;
  fqdn = ci.prebuild.cacheHost;
  fqdnRegex = lib.replaceStrings [ "." ] [ "[.]" ] fqdn;
  address = config.hosts.link.homeAddress;
  clientAddresses = lib.concatMap (name: [
    config.hosts.${name}.homeAddress
    config.hosts.${name}.iotAddress
  ]) clients;
  sources = lib.unique (lib.filter (ip: ip != null) (clientAddresses ++ [ address ]));
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])";
  validIpv4 = ip: ip != null && builtins.match "${octet}\\.${octet}\\.${octet}\\.${octet}" ip != null;
  validAddress = validIpv4 address;
  linkSystem = config.flake.nixosConfigurations.link.config.nixpkgs.hostPlatform.system;
  secretFile = "${inputs.secrets}/nix-cache/link.age";
  secretPath = "/run/agenix/link-nix-cache-signing-key";
  validKey =
    cfg.publicKey != null && builtins.match "[A-Za-z0-9._-]+:[A-Za-z0-9+/]{43}=" cfg.publicKey != null;
  chain = "nixos-link-cache";
  backend = "127.0.0.1:5051";
  router = "127.0.0.1:5052";
  inherit (ci.prebuild) proofPrefix;
  clientSettings = url: {
    substituters = lib.mkForce [
      "${url}?priority=10"
      "https://cache.nixos.org?priority=40"
    ];
    trusted-public-keys = lib.optional validKey cfg.publicKey;
    require-sigs = true;
  };
  publicUpstreams = map (cache: {
    inherit (cache) url;
    public_key = cache.key;
    priority = 20;
    allow_hedging = false;
    on_unavailable = if lib.hasSuffix ".cachix.org" cache.url then "skip" else "fail";
  }) config.caches;
  # Nix base32 alphabet (no e, o, t, u).
  b32 = "[0-9a-df-np-sv-z]";
  noQuery = ''
    if ($args != "") { return 404; }
  '';
  hashQuery = ''
    if ($args !~ "^hash=${b32}{32}$") { return 404; }
  '';
  cacheLocation = target: allowed: extra: {
    proxyPass = "http://${target}";
    extraConfig = ''
      ${lib.concatMapStrings (ip: "allow ${ip}/32;\n") allowed}
      deny all;
      limit_except GET HEAD { deny all; }
      ${extra}
      proxy_buffering off;
      proxy_max_temp_file_size 0;
    '';
  };
  routed = cacheLocation router sources noQuery;
  legacy = cacheLocation backend sources;
  # Only the Link runner can prove closures directly against Harmonia over TLS.
  # Rewrite the normalized, allowlisted path without a new location lookup.
  proof =
    query:
    cacheLocation backend (lib.optional validAddress address) ''
      ${query}
      rewrite ^${proofPrefix}(/.*)$ $1 break;
    '';
  prerequisites = [
    {
      assertion =
        validAddress
        && lib.all (name: validIpv4 config.hosts.${name}.homeAddress) clients
        && lib.all validIpv4 (lib.filter (ip: ip != null) clientAddresses);
      message = "Link cache requires valid Link/client home IPv4 addresses and valid declared IoT addresses in the host registry.";
    }
    {
      assertion = validKey;
      message = "linkCache.enable requires a provisioned Ed25519 cache public key.";
    }
    {
      assertion = builtins.pathExists secretFile;
      message = "linkCache.enable requires private nix-cache/link.age; provision it before enabling.";
    }
  ];
in
{
  config.tack.inputs.ncro.url = "github:manic-systems/ncro/v2.5.0";

  options.linkCache = {
    enable = lib.mkEnableOption "private Link signed cache and gated closure preparation";
    publicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Provisioned Link cache public key; never a placeholder or a private key.";
    };
    pullOnlyHosts = lib.mkOption {
      type = lib.types.listOf (lib.types.enum clients);
      default = [ ];
      description = ''
        Cache clients switched to strict pull-only operation (max-jobs = 0,
        fallback = false). Other enabled clients keep the cache substituter
        and signature trust but retain their local build and fallback defaults.
      '';
    };
  };

  config.linkCache.enable = true;
  config.linkCache.publicKey = "nix-cache.nyc.finnrut.is-1:FdhxTbOxa/QzjWT/D+zv3kt+VQ6w7mujGXuU7oHm0bE=";

  config.configurations.nixos =
    lib.genAttrs clients (name: {
      module =
        { config, ... }:
        lib.mkMerge [
          {
            assertions = [
              {
                assertion = !(lib.elem name cfg.pullOnlyHosts) || cfg.enable;
                message = "linkCache.pullOnlyHosts requires linkCache.enable.";
              }
            ];
          }
          (lib.mkIf cfg.enable {
            assertions = prerequisites ++ [
              {
                assertion = !config.nix.distributedBuilds && config.nix.buildMachines == [ ];
                message = "Link cache clients must not forward builds.";
              }
              {
                assertion = config.nixpkgs.hostPlatform.system == linkSystem;
                message = "Link cache clients must match Link's native build platform.";
              }
            ];
            networking.hosts = lib.optionalAttrs validAddress { ${address} = [ fqdn ]; };
            nix.settings = clientSettings "https://${fqdn}:5050";
          })
          (lib.mkIf (cfg.enable && lib.elem name cfg.pullOnlyHosts) {
            # Opt-in no-local-jobs/no-source-fallback policy; explicit output-copy required.
            nix.settings = {
              max-jobs = 0;
              fallback = false;
            };
          })
        ];
    })
    // {
      link.module =
        { config, ... }:
        {
          imports = [ inputs.ncro.nixosModules.ncro ];
          config = lib.mkIf cfg.enable {
            nix.settings = clientSettings "http://${router}";
            services.prometheus.scrapeConfigs = lib.mkAfter [
              {
                job_name = "ncro";
                static_configs = [
                  {
                    targets = [ router ];
                    labels.instance = "link";
                  }
                ];
              }
              {
                job_name = "harmonia";
                static_configs = [
                  {
                    targets = [ backend ];
                    labels.instance = "link";
                  }
                ];
              }
            ];
            services.ncro = {
              enable = true;
              port = 5052;
              addUpstreamPublicKeys = false;
              openFirewall = false;
              settings = {
                server = {
                  listen = router;
                  cache_priority = 10;
                };
                mesh.enabled = false;
                discovery.enabled = false;
                fallback_cache.enabled = false;
                cache = {
                  negative_ttl = "30s";
                  nar_hedging.enabled = false;
                };
                upstreams = [
                  {
                    url = "http://${backend}";
                    public_key = if validKey then cfg.publicKey else "";
                    priority = 10;
                    allow_hedging = false;
                  }
                ]
                ++ publicUpstreams;
              };
            };
            assertions = prerequisites ++ [
              {
                assertion =
                  config.services.harmonia.cache.settings.bind == backend
                  && config.services.harmonia.cache.signKeyPaths == [ secretPath ]
                  && config.services.harmonia.cache.signKeyPath == null;
                message = "Link cache backend must stay on loopback:5051 with only the agenix signing key.";
              }
              {
                assertion =
                  !config.services.nix-serve.enable
                  && !config.services.harmonia.gc.enable
                  && !config.services.harmonia.daemon.enable;
                message = "Link cache runs only the Harmonia cache: no nix-serve, harmonia-gc or harmonia-daemon.";
              }
              {
                assertion = config.networking.firewall.enable && !config.networking.nftables.enable;
                message = "Link cache exact-source firewall requires the NixOS iptables backend.";
              }
              {
                assertion = !config.nix.distributedBuilds && config.nix.buildMachines == [ ];
                message = "Link must build locally, not forward builds.";
              }
            ];
            networking.hosts = lib.optionalAttrs validAddress { ${address} = [ fqdn ]; };
            age.secrets = lib.mkIf (builtins.pathExists secretFile) {
              link-nix-cache-signing-key = {
                file = secretFile;
                owner = "root";
                group = "root";
                mode = "0400";
                path = secretPath;
              };
            };
            services.harmonia.cache = {
              enable = true;
              # Runtime string, not a Nix path: systemd loads it as credential sign-key-0.
              signKeyPaths = [ secretPath ];
              settings = {
                bind = backend;
                # Same Priority the nix-serve backend advertised.
                priority = 30;
                # On-the-fly zstd would compete with the 1G memory bound.
                enable_compression = false;
              };
            };
            systemd.services.harmonia = {
              # Socket activation alone would hide a bad key until the first request.
              wantedBy = [ "multi-user.target" ];
              preStart = lib.optionalString validKey ''
                actual="$(${config.nix.package}/bin/nix --extra-experimental-features nix-command key convert-secret-to-public < "$CREDENTIALS_DIRECTORY/sign-key-0")"
                if [ "$actual" != ${lib.escapeShellArg cfg.publicKey} ]; then
                  echo "Link cache signing credential does not match configured public key" >&2
                  exit 1
                fi
              '';
              # Resource bounds only; hardening comes from the NixOS Harmonia module.
              serviceConfig = {
                MemoryMax = "1G";
                TasksMax = 128;
                CPUWeight = 20;
                IOWeight = 20;
              };
            };
            security.acme.certs.${fqdn} = {
              domain = fqdn;
              dnsProvider = "cloudflare";
              # Internal DNS shadows challenge subdomains; check public propagation directly.
              dnsResolver = "1.1.1.1:53";
              environmentFile = "/run/agenix/cloudflare-acme-dns01";
              group = config.services.nginx.group;
            };
            systemd.services."acme-order-renew-${fqdn}".unitConfig.ConditionPathExists = [
              "/run/agenix/cloudflare-acme-dns01"
            ];
            services.nginx = {
              enable = true;
              recommendedTlsSettings = true;
              virtualHosts.${fqdn} = {
                listen = [
                  {
                    addr = if validAddress then address else "127.0.0.1";
                    port = 5050;
                    ssl = true;
                    extraParameters = [ "default_server" ];
                  }
                ];
                onlySSL = true;
                useACMEHost = fqdn;
                extraConfig = ''
                  access_log off;
                  if ($http_host !~ "^${fqdnRegex}(?::5050)?$") { return 444; }
                '';
                # nginx emits location keys raw, so `{n}` regexes must be quoted.
                locations."= /nix-cache-info" = routed;
                locations."~ \"^/${b32}{32}\\.narinfo$\"" = routed;
                locations."~ \"^/nar/${b32}{32}\\.nar(?:\\.(?:xz|bz2|gz|zst|br))?$\"" = routed;
                # Existing client-cached Harmonia and nix-serve URLs bypass ncro.
                locations."~ \"^/nar/${b32}{52}\\.nar$\"" = legacy hashQuery;
                locations."~ \"^/nar/${b32}{32}-${b32}{52}\\.nar$\"" = legacy noQuery;
                locations."= ${proofPrefix}/nix-cache-info" = proof noQuery;
                locations."~ \"^${proofPrefix}/${b32}{32}\\.narinfo$\"" = proof noQuery;
                locations."~ \"^${proofPrefix}/nar/${b32}{52}\\.nar$\"" = proof hashQuery;
                locations."/".return = "404";
              };
            };
            networking.firewall = {
              extraCommands = ''
                while iptables -w -D nixos-fw -p tcp --dport 5050 -j ${chain} 2>/dev/null; do :; done
                iptables -w -N ${chain} 2>/dev/null || iptables -w -F ${chain}
                iptables -w -A ${chain} -i lo -s 127.0.0.0/8 -j nixos-fw-accept
                ${lib.concatMapStringsSep "\n" (
                  ip: "iptables -w -A ${chain} -s ${ip}/32 -j nixos-fw-accept"
                ) sources}
                iptables -w -A ${chain} -j nixos-fw-refuse
                iptables -w -I nixos-fw 1 -p tcp --dport 5050 -j ${chain}
              '';
              extraStopCommands = ''
                while iptables -w -D nixos-fw -p tcp --dport 5050 -j ${chain} 2>/dev/null; do :; done
                iptables -w -F ${chain} 2>/dev/null || true
                iptables -w -X ${chain} 2>/dev/null || true
              '';
            };
          };
        };
    };
}
