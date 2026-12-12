{ lib, config, ... }:
let
  inherit (config) observability;
  hostRegistry = config.hosts;
  publication = config.servicePublication;
  hub = config.hosts.${observability.hubHost};
  privateDnsRecords =
    observability.endpoints
    |> lib.filterAttrs (_: endpoint: endpoint.dnsName != null && endpoint.exposure == "private")
    |> lib.mapAttrs' (_: endpoint: lib.nameValuePair endpoint.dnsName hub.homeAddress);
in
{
  flake.modules.nixos.edge =
    {
      lib,
      config,
      pkgs,
      ...
    }:
    let
      dnscryptPort = 6000;
      unboundPort = 5335;
      isObservabilityHub = config.networking.hostName == observability.hubHost;
      isImpa = config.networking.hostName == "impa";
      isObservedResolver = isObservabilityHub || isImpa;
      # The site resolvers that answer for published service names. Other edge
      # importers (desktops via `pc`) keep Blocky's defaults.
      isPublicationResolver = lib.elem config.networking.hostName publication.sites.nyc.internalDnsHosts;
      lanAddress = (hostRegistry.${config.networking.hostName} or { homeAddress = null; }).homeAddress;
      blockGroups = [
        "ads"
        "security"
        "bypass"
        "fakenews"
        "gambling"
      ];

      # Every address a registry host can send DNS queries from, keyed by its
      # registry name. Feeds `clientLookup.clients` below.
      registryClientNames = lib.mapAttrs (
        _: host:
        lib.optional (host.homeAddress != null) host.homeAddress
        ++ lib.optional (host.iotAddress != null) host.iotAddress
        ++ lib.optional (host.wireguard.ipv4Address != null) host.wireguard.ipv4Address
      ) hostRegistry;

      # Loopback is this resolver's own processes, whichever host that is, so
      # it belongs to the local hostname rather than to a fixed entry.
      blockyClientNames = lib.filterAttrs (_: addresses: addresses != [ ]) (
        registryClientNames
        // {
          ${config.networking.hostName} = [
            "127.0.0.1"
            "::1"
          ]
          ++ (registryClientNames.${config.networking.hostName} or [ ]);
        }
      );
      # Impa needs a Blackbox exporter only to run probes against its own
      # loopback-only Unbound and dnscrypt listeners. Keep this small module
      # set in lockstep with Link's diagnostic public-positive checks; it does
      # not assert DO/AD/DNSSEC state, which this Blackbox configuration does
      # not expose as a first-class assertion.
      impaBlackboxDnsConfig = (pkgs.formats.yaml { }).generate "impa-blackbox-dns-checks.yaml" {
        modules = lib.listToAttrs (
          map
            (
              transport:
              lib.nameValuePair "dns_public_positive_${transport}" {
                prober = "dns";
                timeout = "5s";
                dns = {
                  preferred_ip_protocol = "ip4";
                  transport_protocol = transport;
                  query_name = "example.com";
                  query_type = "A";
                  recursion_desired = true;
                  valid_rcodes = [ "NOERROR" ];
                  validate_answer_rrs.fail_if_not_matches_regexp = [
                    "^example\\.com\\..*\\sIN\\sA\\s.+$"
                  ];
                };
              }
            )
            [
              "udp"
              "tcp"
            ]
        );
      };
    in
    {
      # Disable systemd-resolved to allow blocky to bind to port 53
      services.resolved.enable = false;

      # Let blocky bind 10.100.0.1:53 (wg0's address) even before the wg0
      # interface is up, so a slow/failed WireGuard start can't take down the
      # whole DNS resolver. Without this, the missing address yields
      # "bind: cannot assign requested address" and blocky restart-loops.
      boot.kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;

      # Use blocky on localhost for DNS resolution
      networking.nameservers = [
        "127.0.0.1"
        "::1"
      ];

      # Tell NetworkManager not to touch resolv.conf (blocky handles DNS)
      networking.networkmanager.dns = lib.mkForce "none";

      services.dnscrypt-proxy = {
        enable = true;
        settings = {
          listen_addresses = [ "127.0.0.1:${toString dnscryptPort}" ];
          # Do not configure query_log.file: its absence keeps dnscrypt-proxy's
          # on-disk query log disabled.
          ipv6_servers = true;
          # Pinned catalog entries are independently operated and leave filtering to Blocky.
          server_names = [
            "quad9-doh-ip4-port443-nofilter-pri"
            "nextdns"
            "adguard-dns-unfiltered-doh"
            "cloudflare"
          ];
          require_dnssec = true;
          require_nolog = true;
          require_nofilter = true;
          lb_strategy = "wp2";
          sources.public-resolvers = {
            urls = [
              "https://raw.githubusercontent.com/DNSCrypt/dnscrypt-resolvers/master/v3/public-resolvers.md"
              "https://download.dnscrypt.info/resolvers-list/v3/public-resolvers.md"
            ];
            cache_file = "/var/lib/dnscrypt-proxy2/public-resolvers.md";
            minisign_key = "RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3";
          };
        }
        // lib.optionalAttrs isObservedResolver {
          # The monitoring UI also serves its API and WebSocket; dnscrypt-proxy
          # has no metrics-only listener. Keep it local on Link, and expose it
          # on Impa's LAN address solely for Link's central Prometheus (the
          # firewall below permits no other remote client).
          monitoring_ui = {
            enabled = true;
            listen_address = "${
              if isImpa then lanAddress else "127.0.0.1"
            }:${toString observability.endpoints.dnscrypt.port}";
            # Authentication credentials would be stored in the generated TOML
            # in the Nix store. Network confinement is the authentication
            # boundary here, so explicitly disable the upstream example's
            # admin/changeme credentials instead.
            username = "";
            password = "";
            enable_query_log = false;
            privacy_level = 2;
            prometheus_enabled = true;
            prometheus_path = "/metrics";
          };
        };
      };

      services.unbound = {
        enable = true;
        settings = {
          server = {
            interface = [
              "127.0.0.1"
              "::1"
            ];
            port = unboundPort;
            do-ip6 = true;
            access-control = [
              "127.0.0.0/8 allow"
              "::1/128 allow"
            ];
            num-threads = 2;
            msg-cache-slabs = 4;
            rrset-cache-slabs = 4;
            infra-cache-slabs = 4;
            key-cache-slabs = 4;
            cache-max-ttl = 86400;
            # Preserve authoritative TTLs; serve stale data only when refresh is slow or unavailable.
            serve-expired = true;
            serve-expired-client-timeout = 1800;
            serve-expired-ttl = 86400;
            serve-expired-reply-ttl = 30;
            hide-identity = true;
            hide-version = true;
            do-not-query-localhost = false; # required to forward to dnscrypt-proxy on localhost
          }
          // lib.optionalAttrs isObservedResolver {
            # The exporter uses `stats_noreset`; basic statistics do not need
            # Unbound's higher-cardinality extended statistics.
            extended-statistics = false;
          };

          forward-zone = [
            {
              name = ".";
              forward-addr = [ "127.0.0.1@${toString dnscryptPort}" ];
            }
          ];
        };
      }
      // lib.optionalAttrs isObservedResolver {
        # Use the local remote-control socket only. It has administrative
        # authority, so the exporter is the sole additional principal granted
        # access below; no TCP control listener is configured.
        localControlSocketPath = "/run/unbound/unbound.ctl";
      };

      # This is deliberately neither service-published nor part of DNS startup:
      # it is an outbound probe primitive for Link's Prometheus only. It binds
      # Impa's telemetry/LAN address, and the firewall below admits Link alone.
      services.prometheus.exporters.blackbox = lib.mkIf isImpa {
        enable = true;
        listenAddress = lanAddress;
        port = observability.endpoints.blackbox.port;
        configFile = impaBlackboxDnsConfig;
      };

      # The control socket remains owned by Unbound. This identity receives
      # only the Unbound group at exporter service start, which is enough to
      # connect to that socket and does not grant it the control key files.
      users = lib.mkIf isObservedResolver {
        groups.unbound-exporter = { };
        users.unbound-exporter = {
          isSystemUser = true;
          group = "unbound-exporter";
        };
      };

      services.prometheus.exporters.unbound = lib.mkIf isObservedResolver {
        enable = true;
        listenAddress = if isImpa then lanAddress else observability.endpoints.unbound.backendAddress;
        port = observability.endpoints.unbound.port;
        telemetryPath = "/metrics";
        unbound = {
          host = "unix:///run/unbound/unbound.ctl";
          # Unix socket authentication is filesystem-based. Do not give the
          # exporter client-key material it does not need for this transport.
          ca = null;
          certificate = null;
          key = null;
        };
      };

      # The packaged exporter otherwise runs as `unbound` to read its control
      # key. Keep it independent from the resolver's identity and give it only
      # the control-socket group. Its unit orders after/requires Unbound, while
      # Unbound has no dependency on telemetry.
      systemd.services.prometheus-unbound-exporter = lib.mkIf isObservedResolver {
        serviceConfig = {
          User = lib.mkForce "unbound-exporter";
          Group = "unbound-exporter";
          SupplementaryGroups = [ config.services.unbound.group ];
        };
      };

      systemd.services.unbound = {
        after = [ "dnscrypt-proxy.service" ];
        requires = [ "dnscrypt-proxy.service" ];
      };

      services.blocky = {
        enable = true;
        settings = {
          ports.dns = [
            "127.0.0.1:53"
            "[::1]:53"
          ]
          ++ lib.optional (lanAddress != null) "${lanAddress}:53"
          ++ lib.optional isObservabilityHub "${hub.wireguard.ipv4Address}:53";

          ports.http =
            lib.mkIf (isObservabilityHub || isImpa)
              "${if isImpa then lanAddress else "127.0.0.1"}:${toString observability.endpoints.blocky.port}";

          customDNS = lib.mkIf isObservabilityHub {
            customTTL = "5m";
            mapping = privateDnsRecords;
          };

          # Names for the query log and the `client` Prometheus label. Without
          # this blocky falls back to reverse DNS, which here produces two
          # unhelpful results:
          #
          #   * loopback -- by far the largest single source of queries on the
          #     hub -- has no PTR record, so it stays a bare "127.0.0.1";
          #   * the hub's LAN address reverse-resolves to *every* private
          #     service name at once, because customDNS points all of them at
          #     it, and blocky joins them into one 400-character label whose
          #     order is nondeterministic. Every restart therefore mints a
          #     brand-new Prometheus series for the same client.
          #
          # A static map is the highest-priority name source in blocky, ahead
          # of both the in-memory customDNS reverse entries and any rDNS
          # upstream, so it wins in every case. Nothing here is keyed on a
          # client name -- `clientGroupsBlock` maps only `default`, which every
          # client matches whatever it is called, and there is a single
          # `upstreams.groups.default` -- so renaming clients cannot change
          # what gets blocked or which upstream is used.
          clientLookup.clients = blockyClientNames;

          prometheus.enable = isObservabilityHub || isImpa;

          upstreams.groups.default = [
            "127.0.0.1:${toString unboundPort}"
            "[::1]:${toString unboundPort}"
          ];

          # Start serving immediately if the upstream chain
          # (unbound→dnscrypt) isn't ready yet. On first boot dnscrypt may still
          # be fetching its resolver list; Blocky enables the upstreams once
          # the chain comes online.
          upstreams.init.strategy = "fast";

          # Resolve blocklist URLs (raw.githubusercontent.com, …) via unbound
          # directly instead of the system resolver, which is blocky itself —
          # that circular bootstrap is what produced the first-boot
          # "device or resource busy" download failures.
          bootstrapDns = [
            { upstream = "tcp+udp:127.0.0.1:${toString unboundPort}"; }
          ];

          blocking = {
            # Serve immediately and load denylists in the background; a failed
            # first download no longer aborts startup (it retries on refresh).
            loading.strategy = "fast";

            denylists = {
              ads = [
                "https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts"
                "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro.txt"
                "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/popupads.txt"
              ];
              # Malware, phishing, C2 and cryptojacking. The medium feed is the
              # low-false-positive cut of TIF; the full list is 2.2M entries and
              # blocks aggressively enough to catch legitimate sites.
              security = [
                "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.medium.txt"
                "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/fake.txt"
              ];
              # A client speaking DoH resolves around the port 53 redirect in
              # the firewall rules below, so the edge can't keep it on this
              # resolver. DoH endpoints only — the combined
              # doh-vpn-proxy-bypass list would also take out VPN and proxy
              # providers we use deliberately.
              bypass = [
                "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/doh.txt"
              ];
              fakenews = [
                "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-only/hosts"
              ];
              gambling = [
                "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/gambling-only/hosts"
              ];
            };

            # Hagezi's own false-positive fix: the referral and cashback
            # domains that pro.txt breaks. Blocky scopes an allowlist to its
            # own group, so every denylist group needs its own copy.
            allowlists = lib.genAttrs blockGroups (_: [
              "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/whitelist-referral-onlydomains.txt"
            ]);

            clientGroupsBlock.default = blockGroups;
            blockType = "zeroIp";
            blockTTL = "1m";
          };

          caching = {
            minTime = "5m";
            maxTime = "30m";
            prefetching = true;
          }
          // lib.optionalAttrs isPublicationResolver {
            # Blocky holds NXDOMAIN and empty answers for 30m by default
            # (Caching.CacheTimeNegative in Blocky's config/caching.go), so a
            # name queried before its record existed stays unresolvable long
            # after publication. minTime clamps only positive answer records,
            # not this lifetime.
            cacheTimeNegative = "1m";
          };
        };
      };

      networking.firewall = lib.mkIf (lanAddress != null) {
        extraCommands = ''
          iptables -w -N nixos-edge-dns 2>/dev/null || iptables -w -F nixos-edge-dns
          ${lib.optionalString (config.networking.hostName == "link") ''
            # Let NixOS's Podman DNS rules handle traffic to podman0's own address.
            iptables -w -A nixos-edge-dns -p tcp --dport 53 -i podman0 -m addrtype --dst-type LOCAL --limit-iface-in -j RETURN
            iptables -w -A nixos-edge-dns -p udp --dport 53 -i podman0 -m addrtype --dst-type LOCAL --limit-iface-in -j RETURN
          ''}
          iptables -w -A nixos-edge-dns -i lo -s 127.0.0.0/8 -j nixos-fw-accept
          ${lib.concatMapStringsSep "\n" (cidr: "iptables -w -A nixos-edge-dns -s ${cidr} -j nixos-fw-accept")
            (
              publication.sites.nyc.dnsClientCidrs
              ++ lib.optionals isObservabilityHub publication.sites.nyc.vpnClientCidrs
            )
          }
          iptables -w -A nixos-edge-dns -j nixos-fw-refuse
          iptables -w -I nixos-fw 1 -p udp --dport 53 -j nixos-edge-dns
          iptables -w -I nixos-fw 1 -p tcp --dport 53 -j nixos-edge-dns
          ${lib.optionalString isImpa ''
            iptables -w -I nixos-fw 1 -p tcp --dport ${toString observability.endpoints.blocky.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept
            iptables -w -I nixos-fw 2 -p tcp --dport ${toString observability.endpoints.blocky.port} -j nixos-fw-refuse
            iptables -w -I nixos-fw 1 -p tcp --dport ${toString observability.endpoints.blackbox.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept
            iptables -w -I nixos-fw 2 -p tcp --dport ${toString observability.endpoints.blackbox.port} -j nixos-fw-refuse
            iptables -w -I nixos-fw 1 -p tcp --dport ${toString observability.endpoints.dnscrypt.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept
            iptables -w -I nixos-fw 2 -p tcp --dport ${toString observability.endpoints.dnscrypt.port} -j nixos-fw-refuse
            iptables -w -I nixos-fw 1 -p tcp --dport ${toString observability.endpoints.unbound.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept
            iptables -w -I nixos-fw 2 -p tcp --dport ${toString observability.endpoints.unbound.port} -j nixos-fw-refuse
          ''}
        '';
        extraStopCommands = ''
          iptables -w -D nixos-fw -p udp --dport 53 -j nixos-edge-dns 2>/dev/null || true
          iptables -w -D nixos-fw -p tcp --dport 53 -j nixos-edge-dns 2>/dev/null || true
          ${lib.optionalString isImpa ''
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.blocky.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.blocky.port} -j nixos-fw-refuse 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.blackbox.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.blackbox.port} -j nixos-fw-refuse 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.dnscrypt.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.dnscrypt.port} -j nixos-fw-refuse 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.unbound.port} -s ${hostRegistry.link.homeAddress}/32 -j nixos-fw-accept 2>/dev/null || true
            iptables -w -D nixos-fw -p tcp --dport ${toString observability.endpoints.unbound.port} -j nixos-fw-refuse 2>/dev/null || true
          ''}
          iptables -w -F nixos-edge-dns 2>/dev/null || true
          iptables -w -X nixos-edge-dns 2>/dev/null || true
        '';
      };

      systemd.services.blocky = {
        after = [
          "unbound.service"
        ]
        # On link, prefer to start after wg0 so 10.100.0.1 is normally present.
        # `wants` (not `requires`) + ip_nonlocal_bind means a wg0 failure
        # degrades gracefully instead of taking blocky down.
        ++ lib.optionals isObservabilityHub [ "wireguard-wg0.service" ];
        requires = [ "unbound.service" ];
        wants = lib.optionals isObservabilityHub [ "wireguard-wg0.service" ];
      };
    };

  flake.modules.nixos.pc = {
    imports = [ config.flake.modules.nixos.edge ];
  };
}
