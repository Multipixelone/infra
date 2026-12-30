{
  config,
  inputs,
  lib,
  ...
}:
let
  # Forgejo is authoritative (see modules/ci/forgejo.nix).
  endpointRunbook = "https://git.finnrut.is/${config.flake.meta.owner.username}/${config.flake.meta.repo.name}/src/branch/${config.flake.meta.repo.defaultBranch}/docs/observability-phase1.md#endpoint-alert-response";
  inherit (config) observability;
  hostRegistry = config.hosts;
  # Named `viz`, not `grafana`: the module's inner `let` already binds
  # `grafana` to the endpoint registry entry.
  viz = import ../../lib/grafana.nix { inherit lib; };
  inherit (config.flake.meta.owner) email username;
  serviceInventory = config.flake.servicePublicationInventory;
  declaredExcusalNames = builtins.attrNames config.observability.slo.excusals;
  everyApplicationExcusalIsDeclared = lib.all (
    application: lib.all (signal: lib.elem signal declaredExcusalNames) application.excusedWhen
  ) (builtins.attrValues config.servicePublication.applications);
  localCutover = config.servicePublication.rollout.enableLocalCutover;
  grafanaCanonical = serviceInventory.applications.grafana.canonical;
  homepageCanonical = serviceInventory.applications.homepage.canonical;
  # Each of these servers binds a single address, so it has to be the one the
  # generated proxy dials. Reading it back from the inventory means a proxy
  # move (link -> impa) flips loopback to the LAN address on its own, instead
  # of binding the LAN address unconditionally and 502ing while link is still
  # its own proxy.
  homepageBindAddress = serviceInventory.routes."homepage/root".backendAddress;
  grafanaBindAddress = serviceInventory.routes."grafana/root".backendAddress;
  # Homepage tiles come from the service-publication registry, so every
  # application registered there is listed automatically. Links use the
  # canonical hostname (blocky resolves it for every trusted client); the
  # status dot probes the backend health target directly because Homepage
  # checks server-side from link, which must not depend on its own proxy or
  # DNS path to report a backend down.
  homepageServiceGroups =
    let
      listed = lib.filterAttrs (
        _: application: application.homepage.enable
      ) config.servicePublication.applications;
      entries = lib.mapAttrsToList (
        name: application:
        let
          routes = builtins.filter (route: route.application == name) (
            builtins.attrValues serviceInventory.routes
          );
          rootRoutes = builtins.filter (route: route.pathPrefix == "/") routes;
          monitorRoute = builtins.head (if rootRoutes == [ ] then routes else rootRoutes);
        in
        {
          inherit (application) homepage;
          displayName =
            if application.homepage.name != null then application.homepage.name else lib.toSentenceCase name;
          entry = {
            href = "https://${serviceInventory.applications.${name}.canonical}";
            siteMonitor = "${monitorRoute.backend.scheme}://${monitorRoute.backendAddress}:${toString monitorRoute.backend.port}${monitorRoute.health.path}";
          }
          // lib.optionalAttrs (application.homepage.description != null) {
            inherit (application.homepage) description;
          }
          // lib.optionalAttrs (application.homepage.icon != null) {
            inherit (application.homepage) icon;
          };
        }
      ) listed;
    in
    lib.mapAttrsToList (group: groupEntries: {
      ${group} = map (item: { ${item.displayName} = item.entry; }) (
        lib.sortOn (item: item.displayName) groupEntries
      );
    }) (builtins.groupBy (item: item.homepage.group) entries);
  publicationSiteName = config.servicePublication.applications.grafana.site;
  publicationSite = config.servicePublication.sites.${publicationSiteName};
  effectiveTrustedCidrs =
    if localCutover then publicationSite.trustedClientCidrs else observability.trustedClientCidrs;
  hub = config.hosts.${observability.hubHost};
  nodeEntries = lib.mapAttrsToList (
    registryName: target:
    target
    // {
      hostName = hostRegistry.${registryName}.hostName;
    }
  ) observability.nodes;
  nodeHostNames = map (node: node.hostName) nodeEntries;
  requiredNodeHostNames = map (node: node.hostName) (
    builtins.filter (node: node.alertOnDown) nodeEntries
  );
  regexFor = values: lib.concatStringsSep "|" (map lib.escapeRegex values);
  nodeHostRegex = regexFor nodeHostNames;
  nodeJobRegex = "(${nodeHostRegex})-node";
  requiredNodeHostRegex = regexFor requiredNodeHostNames;
  requiredNodeJobRegex = "(${requiredNodeHostRegex})-node";
  resolverEntries =
    lib.mapAttrsToList
      (registryName: publicationHost: {
        inherit registryName;
        hostName = hostRegistry.${registryName}.hostName;
        inherit (publicationHost.addresses) lan;
      })
      (
        lib.filterAttrs (
          _: publicationHost:
          publicationHost.site == config.servicePublication.applications.grafana.site
          && publicationHost.capabilities.internalDns
        ) config.servicePublication.hosts
      );
  resolverHostRegex = regexFor (map (resolver: resolver.hostName) resolverEntries);
  endpointList = observability.endpoints |> builtins.attrValues;
  privateEndpoints = builtins.filter (endpoint: endpoint.exposure == "private") endpointList;
  probedEndpoints = builtins.filter (endpoint: endpoint.probe != null) endpointList;
  # An application published to the internet is held to the public latency
  # objective; everything else to the internal one. Both cutover branches used
  # to hardcode "internal", which is why `PublicSloLatencyHigh` could never
  # fire no matter how slow a public endpoint got.
  sloClassFor =
    application:
    if (serviceInventory.applications.${application}.public or false) then "public" else "internal";
  # Blackbox reads `valid_status_codes` and `timeout` only from a module -- it
  # accepts neither as a URL parameter -- so a route whose health contract is
  # not "any 2xx" cannot be expressed by labelling its target. Every generated
  # internal probe shared one 2xx-only module, which permanently scored down
  # any route that answers something else by design (copyparty's `/s/` answers
  # 401 or 403 depending on the client: proof that the Access bypass carried
  # the request all the way to copyparty, where a challenge would have been a
  # 302). The contract was in
  # the registry the whole time and simply never reached the exporter.
  #
  # Derive one module per distinct contract actually present in the registry
  # and let each target name its own. Nothing here knows about a particular
  # service: a new contract mints a new module on its own.
  # Edge-only origins intentionally deny direct requests. Deploy smoke pins
  # those probes to the origin; a recurring DNS-based request hits Access
  # instead and cannot measure authenticated application availability.
  splitDnsProbes = builtins.filter (
    probe: !(probe.edgeOnly or false)
  ) serviceInventory.internalProbes;
  internalProbeContract = probe: {
    statuses = lib.sort (a: b: a < b) (lib.unique probe.expectedStatuses);
    inherit (probe) timeoutSeconds;
  };
  internalProbeModuleName =
    contract:
    "https_internal_${
      lib.concatMapStringsSep "_" toString contract.statuses
    }_${toString contract.timeoutSeconds}s";
  internalProbeModules = lib.listToAttrs (
    map (
      contract:
      lib.nameValuePair (internalProbeModuleName contract) {
        prober = "http";
        timeout = "${toString contract.timeoutSeconds}s";
        http = {
          preferred_ip_protocol = "ip4";
          follow_redirects = true;
          fail_if_not_ssl = true;
          valid_status_codes = contract.statuses;
        };
      }
    ) (lib.unique (map internalProbeContract splitDnsProbes))
  );
  # These are deliberately diagnostic-only public-positive modules.  The
  # canonical `dns` module below checks a generated private publication record
  # and remains the availability signal for private-record correctness.
  dnsCheckModuleName = transport: "dns_public_positive_${transport}";
  dnsCheckModules = lib.listToAttrs (
    map
      (
        transport:
        lib.nameValuePair (dnsCheckModuleName transport) {
          prober = "dns";
          timeout = "5s";
          dns = {
            preferred_ip_protocol = "ip4";
            transport_protocol = transport;
            query_name = "example.com";
            query_type = "A";
            recursion_desired = true;
            valid_rcodes = [ "NOERROR" ];
            # Require a positive A answer without pinning a public address owned by
            # somebody else. `example.com` is an operator-neutral stable fixture.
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
  blackboxModules = {
    plex_direct = {
      prober = "http";
      timeout = "${toString serviceInventory.routes."plex/root".health.timeoutSeconds}s";
      http = {
        preferred_ip_protocol = "ip4";
        follow_redirects = false;
        valid_status_codes = serviceInventory.routes."plex/root".health.expectedStatuses;
      };
    };
    http_internal = {
      prober = "http";
      timeout = "5s";
      http = {
        preferred_ip_protocol = "ip4";
        follow_redirects = true;
      };
    };
    # The generic pre-cutover HTTPS module: no per-route contract exists on
    # that path, so it keeps Blackbox's 2xx default.
    https_internal = {
      prober = "http";
      timeout = "8s";
      http = {
        preferred_ip_protocol = "ip4";
        follow_redirects = true;
        fail_if_not_ssl = true;
      };
    };
    dns = {
      prober = "dns";
      timeout = "5s";
      dns = {
        preferred_ip_protocol = "ip4";
        query_name = "grafana.nyc.finnrut.is";
        query_type = "A";
        validate_answer_rrs.fail_if_not_matches_regexp = [
          "^grafana\\.nyc\\.finnrut\\.is.*192\\.168\\.6\\.50$"
        ];
      };
    };
  }
  // dnsCheckModules
  // internalProbeModules;
  # After the service-publication cutover, its generated internal HTTPS probe
  # is the user-visible health check. Keeping the old direct-backend probe as
  # well made every logical endpoint appear once as internal and once as
  # private, and counted both copies independently in the SLO.
  #
  # Before the cutover every internal probe shares one module, named by the
  # job. After it each target selects its own through `__probe_module`, which
  # a relabel rule turns into `__param_module`; the `__` prefix is what keeps
  # the selector out of the final label set, so the series are exactly the
  # ones the per-route `path` label already defines.
  internalProbeModule = if localCutover then null else "http_internal";
  internalProbeModuleLabel = if localCutover then "__probe_module" else null;
  # One canonical host can publish several routes (copyparty answers on `/`,
  # `/s/` and `/.cpr/ui.css`). Without a per-route label every one of those
  # targets carried an identical label set, so Prometheus folded them into a
  # single series that each scrape overwrote in turn -- `probe_success` for the
  # endpoint flapped between the routes' results instead of reporting any of
  # them. `path` is the distinguishing label because it is what a reader of a
  # panel legend or an alert can act on; the route key is an internal name.
  # Every consumer aggregates with `by (endpoint, ...)`, so this stays one SLO
  # series per endpoint, taken from its worst route.
  internalProbes =
    if localCutover then
      map (probe: {
        targets = [ "https://${probe.canonical}${probe.path}" ];
        labels = {
          endpoint = probe.canonical;
          inherit (probe) path;
          __probe_module = internalProbeModuleName (internalProbeContract probe);
          scope = "internal";
          access_path = "published";
          slo_class = sloClassFor serviceInventory.routes.${probe.routeKey}.application;
          resolver = probe.resolverHost;
        };
      }) splitDnsProbes
    else
      map (endpoint: {
        targets = [
          "http://${endpoint.backendAddress}:${toString endpoint.port}${endpoint.probe.internalPath}"
        ];
        labels = {
          endpoint = endpoint.dnsName;
          scope = "internal";
          access_path = "direct";
          slo_class = endpoint.probe.sloClass;
        };
      }) probedEndpoints;
  privateProbes =
    if localCutover then
      [ ]
    else
      map (endpoint: {
        targets = [ "https://${endpoint.dnsName}${endpoint.probe.privatePath}" ];
        labels = {
          endpoint = endpoint.dnsName;
          scope = "private";
          access_path = "published";
          slo_class = endpoint.probe.sloClass;
        };
      }) (builtins.filter (endpoint: endpoint.probe.privatePath != null) probedEndpoints);

  cloudflareSecret = "${inputs.secrets}/cloudflare/acme-dns01.age";
  grafanaSecret = "${inputs.secrets}/grafana/admin.age";
  hasCloudflareSecret = builtins.pathExists cloudflareSecret;
  hasGrafanaSecret = builtins.pathExists grafanaSecret;
  activationReady = hasCloudflareSecret && hasGrafanaSecret;
  runtimeCloudflareSecret = "/run/agenix/cloudflare-acme-dns01";
  runtimeGrafanaSecret = "/run/agenix/grafana-admin";
  requiredRuntimeSecrets = [
    runtimeCloudflareSecret
    runtimeGrafanaSecret
  ];

  # Loopback interfaces and container/VM bridges carry no signal worth a
  # panel, and their names would crowd out the one physical NIC.
  realInterfaces = ''device!~"lo|veth.*|podman.*|br-.*|virbr.*|docker.*|tailscale.*|wg.*|zt.*"'';
  realFilesystems = ''fstype!~"tmpfs|ramfs|overlay|nsfs|squashfs|fuse.*|autofs"'';
  # Partitions duplicate their parent disk's counters.
  wholeDisks = ''device=~"nvme[0-9]+n[0-9]+|sd[a-z]|mmcblk[0-9]+"'';
  sloTargetPercent = observability.slo.availability * 100;
  # Only the generated service-publication probes represent user-facing
  # endpoints. Other blackbox jobs may also carry an `endpoint` label (for
  # example the Tautulli exporter's readiness check), but folding those into
  # the rolling SLO makes an observability component consume a service's
  # availability budget.
  sloProbeSelector = ''job=~"blackbox-internal|blackbox-private",endpoint!=""'';
  effectiveProbeSuccess = "((probe_success{${sloProbeSelector}} and (up{${sloProbeSelector}} == 1)) or up{${sloProbeSelector}})";
  # Diagnostic checks never enter the endpoint SLO. Default exact-label
  # matching keeps resolver/layer/vantage/transport/ip_family/check distinct.
  dnsDiagnosticSelector = ''job="blackbox-dns-checks"'';
  # A reachable Blackbox exporter without a probe result is a failed
  # diagnostic assertion, not a healthy one. The zero-valued fallback retains
  # every target label from `up` without inventing a target when both metrics
  # are absent. Default matching deliberately retains the complete diagnostic
  # identity rather than collapsing contracts which share a resolver.
  dnsDiagnosticEffectiveSuccess = "((probe_success{${dnsDiagnosticSelector}} and (up{${dnsDiagnosticSelector}} == 1)) or (0 * up{${dnsDiagnosticSelector}}))";
  dnsDiagnosticAlertExpr = "${dnsDiagnosticEffectiveSuccess} == 0";
  canonicalDnsProbeAlertExpr = ''min by (resolver) ((probe_success{job="blackbox-dns"} and (up{job="blackbox-dns"} == 1)) or up{job="blackbox-dns"}) == 0'';
  # Collection is healthy only when a reachable exporter reports `unbound_up`
  # as one. `unless` therefore catches false, absent, and stale status while
  # leaving an unreachable exporter to the generic scrape-down alert.
  unboundStatsCollectionAlertExpr = ''(up{job="unbound"} == 1) unless on (job, instance, resolver) (unbound_up{job="unbound"} == 1)'';
  endpointProbeSuccess = "min by (endpoint, slo_class) (${effectiveProbeSuccess})";
  endpointAvailabilityExpr = "avg_over_time(${endpointProbeSuccess}[${observability.slo.window}:1m]) and on (endpoint, slo_class) ${endpointProbeSuccess}";
  endpointProbeSuccessUnexcused = "${endpointProbeSuccess} unless on (endpoint, slo_class) endpoint:excused == 1";
  endpointGoodMinutesExpr = "sum_over_time(endpoint:probe_success_unexcused[7d])";
  endpointCountedMinutesExpr = "count_over_time(endpoint:probe_success_unexcused[7d])";
  endpointAvailabilityUnexcusedExpr = "endpoint:good_minutes_7d / endpoint:counted_minutes_7d and on (endpoint, slo_class) ${endpointProbeSuccess}";
  endpointExcusedSecondsExpr = "sum_over_time(endpoint:excused[7d]) * 60";
  endpointExcusedExpr = "max by (endpoint, slo_class) (endpoint:excusal_signal)";
  endpointErrorBudgetRemainingExpr = "1 - ((1 - endpoint:availability_7d) / ${
    toString (1.0 - observability.slo.availability)
  })";
  # Dependency metadata is advisory: an unknown endpoint still alerts. Keep it
  # out of the availability recordings, whose identity remains endpoint/SLO.
  # Specific Plex alerts own a known direct result from the first evaluation,
  # rather than relying on Alertmanager seeing an inhibitor before group_wait.
  # Missing/unreachable direct telemetry preserves the generic fallback.
  plexDirectSelector = ''job="blackbox-plex-direct",endpoint="${serviceInventory.applications.plex.canonical}",access_path="direct"'';
  plexDirectKnown = "min by (endpoint) ((probe_success{${plexDirectSelector}} == 0 or probe_success{${plexDirectSelector}} == 1) and (up{${plexDirectSelector}} == 1))";
  endpointDownExpr = ''
    (
    (endpoint:probe_success_unexcused == 0)
      * on (endpoint, slo_class) group_left (backend_host, site, probe_exporter, access_path)
        endpoint:alert_dependencies
    or
    ((endpoint:probe_success_unexcused == 0)
      unless on (endpoint, slo_class) endpoint:alert_dependencies)
    ) unless on (endpoint) (${plexDirectKnown})
  '';
  # Blackbox records the full timeout as a probe's *duration* when it gives up,
  # so percentiling the raw series turns every outage into a latency
  # regression: actual.nyc.finnrut.is reported a p95 of 1.95s while every
  # request it actually served came back in 28ms -- all 77 "slow" samples were
  # 8s timeouts sitting inside its 229 failed probes. That is the same incident
  # EndpointDown and the error budget already report, so the latency alert only
  # duplicated them, and the artifact buried the slow-*success* regression this
  # SLI exists to catch. Condition on success first. No `on (...)`: both series
  # come from the same probe and carry an identical label set (job, instance,
  # endpoint, path, resolver, scope, slo_class), so the default full-label
  # match is the correct one.
  sloProbeDurationOk = "(probe_duration_seconds{${sloProbeSelector}} and probe_success{${sloProbeSelector}} == 1)";
  # A subquery, not a plain range, because the success filter has to be applied
  # per scrape before the quantile ever sees the sample. Recording the filtered
  # series in a first stage would evaluate faster but would need a seven-day
  # warm-up before this SLI meant anything -- the sparse-window trap that
  # produced the false alarm in the first place. The trailing `and` is the
  # liveness gate: a removed probe must stop reporting instead of coasting on
  # history still inside the range.
  endpointLatencyExpr = "max by (endpoint, slo_class) (quantile_over_time(0.95, ${sloProbeDurationOk}[${observability.slo.window}:1m]) and probe_duration_seconds{${sloProbeSelector}})";
  # Whether an endpoint has a full window of history behind every sub-series
  # its SLI is built from. The probe series are keyed by (endpoint, slo_class,
  # resolver, path) while both SLIs collapse them with `max by`/`min by
  # (endpoint, slo_class)`, so an endpoint can be old while one of its
  # contributing series is hours old: a new resolver, or a new route minting a
  # new `path`. The old gate asked `min by (endpoint, slo_class)` of the probe
  # vector a window back, which the *siblings* answered -- the endpoint read as
  # eligible and the sparse newcomer went straight to the alert. radarr is the
  # case in the field: a deploy minted `path="/ping", resolver="impa"`, and with
  # 17 samples one 1.63s startup probe put its p95 at 1065ms against a 250ms
  # objective, which `max by` then published as the whole endpoint's latency.
  # It decayed to 98ms as samples accumulated, so the alert was reporting the
  # sample count, not the service.
  #
  # Re-grouping the old expression by (endpoint, slo_class, resolver, path)
  # does not fix it: `and on (endpoint, slo_class)` is a set operator, so a
  # finer-grained right-hand side still matches on the coarse subset and the
  # mature siblings still supply the sample. The gate has to say *every*
  # contributing series is old enough, not *some*.
  #
  # Cardinality, not identity. Matching each current series against itself a
  # window back would be the direct statement, but the labels that identify a
  # sub-series are exactly the ones that churn: `path` landed three commits
  # ago, `instance` was renormalized from a URL to a hostname, and
  # `blackbox-private` was retired -- so today an identity match finds nothing
  # in common and every endpoint would be suppressed. Counting is immune to a
  # relabel because it never compares labels.
  #
  # `<=` and not `==` because a *removed* resolver or route must not suppress
  # a healthy endpoint. Removal lowers the current count below the historical
  # one and stays eligible forever; an addition raises it and suppresses only
  # until the newcomer is itself a window old. A simultaneous add and remove of
  # equal cardinality is the residual blind spot a count cannot see, and it
  # buys the permanent-ineligibility failure being avoided here.
  sloProbePresence = "(probe_success{${sloProbeSelector}} or up{${sloProbeSelector}})";
  sloProbePresenceAtWindowStart = "((probe_success{${sloProbeSelector}} offset ${observability.slo.window}) or (up{${sloProbeSelector}} offset ${observability.slo.window}))";
  sloWindowEligibility = "(count by (endpoint, slo_class) (${sloProbePresence}) <= count by (endpoint, slo_class) (${sloProbePresenceAtWindowStart}))";
  # One global latency threshold fits nothing. `latencySeconds` was 1s/2s while
  # every published endpoint answered in 22-163ms, so the alert sat 6-46x above
  # the behaviour it was supposed to watch and could not have caught a tenfold
  # regression on the fastest services. Publish the objective as a series
  # instead, one per application, so each endpoint is compared against its own
  # number and the alert expression stops embedding a constant.
  #
  # A recording rule's expression has to be an instant vector, so a scalar
  # objective travels as `vector(n)` carrying the join labels statically. The
  # rules are cheap -- 19 constants at the 1m group interval -- and the value
  # ends up queryable, which is what lets a dashboard draw the objective beside
  # the SLI per endpoint rather than as one flat line.
  latencyObjectiveRule =
    {
      endpoint,
      sloClass,
      seconds,
    }:
    {
      record = "endpoint:latency_objective_seconds";
      expr = "vector(${toString seconds})";
      labels = {
        inherit endpoint;
        slo_class = sloClass;
      };
    };
  latencyObjectiveRules = lib.mapAttrsToList (
    applicationName: application:
    let
      sloClass = sloClassFor applicationName;
    in
    latencyObjectiveRule {
      endpoint = application.canonical;
      inherit sloClass;
      seconds =
        if application.latencyObjectiveSeconds != null then
          application.latencyObjectiveSeconds
        else
          observability.slo.latencySeconds.${sloClass};
    }
  ) serviceInventory.applications;
  # A service-publication route can be registered without becoming a generated
  # SLO probe. Only generate excusal series for applications that really
  # contribute an endpoint SLI, so unused metadata cannot mint an orphan rule.
  probedSloApplicationNames = lib.unique (
    map (probe: serviceInventory.routes.${probe.routeKey}.application) splitDnsProbes
  );
  # Keep each registry reference and emitted signal distinct until the ordered
  # endpoint-level max below. That prevents two signals for one application
  # from producing duplicate recording-rule label sets.
  excusalRule =
    {
      endpoint,
      sloClass,
      excusalReference,
      signal,
    }:
    {
      record = "endpoint:excusal_signal";
      expr = ''max(excusal_active{signal="${signal}"})'';
      labels = {
        inherit endpoint;
        slo_class = sloClass;
        excusal = excusalReference;
        inherit signal;
      };
    };
  excusalRules = lib.concatMap (
    applicationName:
    let
      application = config.servicePublication.applications.${applicationName};
      sloClass = sloClassFor applicationName;
    in
    map (
      excusalReference:
      excusalRule {
        endpoint = serviceInventory.applications.${applicationName}.canonical;
        inherit sloClass;
        inherit excusalReference;
        signal = config.observability.slo.excusals.${excusalReference}.name;
      }
    ) application.excusedWhen
  ) probedSloApplicationNames;
  # The join, shared by the alert and by its promtool case so the test cannot
  # drift from the rule it certifies. `on (endpoint, slo_class)` and not a bare
  # comparison: the objective series carries only those two labels, while the
  # SLI is already aggregated to exactly them.
  sloLatencyBreachExpr =
    sloClass:
    ''endpoint:latency_p95_7d{slo_class="${sloClass}"} > on (endpoint, slo_class) endpoint:latency_objective_seconds'';
  # The whole alert body, breach joined to the window gate, so the promtool
  # case exercises the same string the rule ships rather than a reconstruction
  # of it. Comparison binds tighter than `and`, so the gate's own parentheses
  # are what keep this from parsing as `(breach and count(...)) <= count(...)`.
  sloLatencyAlertExpr =
    sloClass: "${sloLatencyBreachExpr sloClass} and on (endpoint, slo_class) ${sloWindowEligibility}";
  sloErrorBudgetBreachAndEligibilityExpr = "endpoint:error_budget_remaining_7d < 0 and on (endpoint, slo_class) ${sloWindowEligibility}";
  sloErrorBudgetExhaustedExpr = "${sloErrorBudgetBreachAndEligibilityExpr} and on (endpoint, slo_class) (endpoint:counted_minutes_7d > 2520)";
  # The instance matcher also excludes pre-normalization history whose label
  # was an IP address. It is better to show a gap across this one-time schema
  # migration than leak transport addresses back into a host legend.
  hostJobSelector = ''job=~"${nodeJobRegex}",instance=~"${nodeHostRegex}"'';
  requiredNodeJobSelector = ''job=~"${requiredNodeJobRegex}",instance=~"${requiredNodeHostRegex}"'';
  # Prometheus retains `up = 0` when a configured exporter cannot be scraped,
  # but a missing target would otherwise disappear from a table entirely.
  # Generate a -1 scaffold from the same node inventory as the scrape jobs: a
  # real 0/1 wins under max(), while an absent target remains as NO DATA.
  hostExporterScaffold = lib.concatMapStringsSep "\n      or " (
    hostName: ''label_replace(vector(-1), "instance", "${hostName}", "", "")''
  ) nodeHostNames;
  hostExporterStatus = ''
    max by (instance) (
      up{${hostJobSelector}}
      or ${hostExporterScaffold}
    )
  '';
  hostStatusMappings = [
    {
      type = "value";
      options = {
        "-1" = {
          text = "NO DATA";
          color = "gray";
          index = 2;
        };
        "0" = {
          text = "DOWN";
          color = "red";
          index = 1;
        };
        "1" = {
          text = "UP";
          color = "green";
          index = 0;
        };
      };
    }
    {
      type = "special";
      options = {
        match = "null+nan";
        result = {
          text = "NO DATA";
          color = "gray";
          index = 3;
        };
      };
    }
  ];

  baseDashboards = {
    "home.json" = viz.dashboard {
      uid = "home";
      title = "Home";
      tags = [
        "provisioned"
        "home"
      ];
      description = "One screen for the whole stack, and the index to everything else.";
      refresh = "1m";
      preload = true;
      rows = [
        [ (viz.row "Is anything wrong?") ]
        [
          (viz.panel {
            title = "Alerts firing";
            type = "stat";
            w = 5;
            h = 6;
            expr = ''count(ALERTS{alertstate="firing"}) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 1;
              }
              {
                color = "red";
                value = 5;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "area";
            };
            links = [
              (viz.dataLink {
                title = "Open the alerts dashboard";
                url = "/d/alerts/alerts?\${__url_time_range}";
              })
            ];
          })
          (viz.panel {
            title = "Endpoints up";
            type = "gauge";
            w = 5;
            h = 6;
            expr = "sum(min by (endpoint) (probe_success{${sloProbeSelector}})) / count(min by (endpoint) (probe_success{${sloProbeSelector}}))";
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 2;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.95;
              }
              {
                color = "green";
                value = 1;
              }
            ];
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Scrape targets down";
            type = "stat";
            w = 4;
            h = 6;
            expr = "count(up == 0) or vector(0)";
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Failed units";
            type = "stat";
            w = 4;
            h = 6;
            expr = ''max by (instance) (node_systemd_units{${hostJobSelector},state="failed"})'';
            legend = "{{instance}}";
            unit = viz.units.none;
            decimals = 0;
            noValue = "0";
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Logs flowing";
            type = "stat";
            w = 6;
            h = 6;
            description = "Lines per second reaching Loki. A flat zero means the write path is broken, not that the box is quiet.";
            expr = ''sum(rate(loki_write_sent_entries_total{instance="link"}[$__rate_interval]))'';
            unit = viz.units.ops;
            decimals = 2;
            thresholds = [
              { color = "red"; }
              {
                color = "green";
                value = 0.001;
              }
            ];
            options.colorMode = "background";
          })
        ]
        [ (viz.row "Host") ]
        [
          (viz.panel {
            title = "CPU";
            type = "gauge";
            w = 4;
            h = 7;
            expr = ''100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{${hostJobSelector},mode="idle"}[$__rate_interval])))'';
            legend = "{{instance}}";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 85;
              }
              {
                color = "red";
                value = 95;
              }
            ];
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Memory";
            type = "gauge";
            w = 4;
            h = 7;
            expr = "100 * clamp_min(1 - (max by (instance) (node_memory_MemAvailable_bytes{${hostJobSelector}}) / max by (instance) (node_memory_MemTotal_bytes{${hostJobSelector}})), 0)";
            legend = "{{instance}}";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 80;
              }
              {
                color = "red";
                value = 90;
              }
            ];
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Root disk";
            type = "gauge";
            w = 4;
            h = 7;
            expr = ''100 * max by (instance) (1 - (node_filesystem_avail_bytes{${hostJobSelector},mountpoint="/"} / node_filesystem_size_bytes{${hostJobSelector},mountpoint="/"}))'';
            legend = "{{instance}}";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 80;
              }
              {
                color = "red";
                value = 90;
              }
            ];
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Load and host uptime";
            # A table, not a stat: three metrics across every host is a grid,
            # and a `stat` renders a grid as one big labelled number per
            # series. At four hosts that was twelve numbers in a third of a
            # row. A table puts the host in a column and scrolls when the
            # fleet grows, which a stat cannot.
            type = "table";
            w = 8;
            h = 7;
            description = "Host uptime is time since the host booted, not service availability or incident duration.";
            targets = [
              {
                expr = "max by (instance) (node_load1{${hostJobSelector}})";
                instant = true;
                format = "table";
              }
              {
                expr = "count by (instance) (count by (instance, cpu) (node_cpu_seconds_total{${hostJobSelector}}))";
                instant = true;
                format = "table";
              }
              {
                expr = "max by (instance) (node_time_seconds{${hostJobSelector}} - node_boot_time_seconds{${hostJobSelector}})";
                instant = true;
                format = "table";
              }
            ];
            transformations = viz.joinedInstantTable {
              keyField = "instance";
              keyLabel = "Host";
              columns = [
                "Load 1m"
                "Cores"
                "Host uptime"
              ];
            };
            unit = viz.units.short;
            decimals = 2;
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Load 1m";
                  desc = true;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Host" [ viz.pillCell ])
              (viz.overrideByName "Cores" [
                {
                  id = "decimals";
                  value = 0;
                }
              ])
              (viz.overrideByName "Host uptime" [
                {
                  id = "unit";
                  value = viz.units.duration;
                }
                {
                  id = "decimals";
                  value = 0;
                }
              ])
            ];
          })
          (viz.panel {
            title = "Media";
            type = "stat";
            w = 4;
            h = 7;
            targets = [
              {
                expr = "media:plex_streams or vector(0)";
                legend = "Plex streams";
              }
              {
                expr = "media:arr_queue_items or vector(0)";
                legend = "Downloads queued";
              }
            ];
            unit = viz.units.short;
            # Streams and queued items are integers.
            decimals = 0;
            thresholds = [ { color = "text"; } ];
            options = {
              graphMode = "none";
              colorMode = "none";
              textMode = "value_and_name";
              orientation = "horizontal";
            };
          })
        ]
        [ (viz.row "DNS") ]
        [
          (viz.panel {
            title = "DNS query rate";
            type = "stat";
            w = 4;
            h = 6;
            expr = "sum(rate(blocky_query_total[$__rate_interval]))";
            unit = viz.units.reqps;
            decimals = 1;
            thresholds = [ { color = "blue"; } ];
            options = {
              graphMode = "area";
              showPercentChange = true;
            };
            links = [
              (viz.dataLink {
                title = "Open the DNS dashboard";
                url = "/d/dns/dns?\${__url_time_range}";
              })
            ];
          })
          (viz.panel {
            title = "Blocked";
            type = "stat";
            w = 4;
            h = 6;
            expr = ''sum(rate(blocky_response_total{response_type="BLOCKED"}[$__rate_interval])) / sum(rate(blocky_response_total[$__rate_interval]))'';
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 1;
            thresholds = [ { color = "purple"; } ];
            options.graphMode = "area";
            links = [
              (viz.dataLink {
                title = "Open the DNS dashboard";
                url = "/d/dns/dns?\${__url_time_range}";
              })
            ];
          })
          (viz.panel {
            title = "Cache hit rate";
            type = "gauge";
            w = 4;
            h = 6;
            expr = "sum(rate(blocky_cache_hits_total[$__rate_interval])) / (sum(rate(blocky_cache_hits_total[$__rate_interval])) + sum(rate(blocky_cache_misses_total[$__rate_interval])))";
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 2;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.6;
              }
              {
                color = "green";
                value = 0.85;
              }
            ];
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Upstream p95";
            type = "stat";
            w = 4;
            h = 6;
            description = "95th percentile for queries that actually leave the box. The all-traffic p95 is ~5ms regardless of upstream health, because most requests are answered from cache or a blocklist.";
            expr = ''histogram_quantile(0.95, sum by (le) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED"}[$__rate_interval])))'';
            unit = viz.units.seconds;
            decimals = 2;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.3;
              }
              {
                color = "red";
                value = 1.0;
              }
            ];
            options = {
              graphMode = "area";
              showPercentChange = true;
              percentChangeColorMode = "inverted";
            };
          })
          (viz.panel {
            title = "DNS traffic";
            w = 8;
            h = 6;
            description = "The shape four scalars cannot give you: a fat orange BLOCKED layer or any visible red err layer is legible from across the room.";
            expr = "sum by (response_type) (rate(blocky_request_duration_seconds_count[$__rate_interval]))";
            legend = "{{response_type}}";
            unit = viz.units.reqps;
            min = 0;
            decimals = 1;
            custom = {
              fillOpacity = 55;
              lineWidth = 0;
              stacking = {
                mode = "normal";
                group = "A";
              };
              insertNulls = 90000;
            };
            options = {
              # A six-row calc table would eat the whole tile at this height.
              legend = {
                showLegend = true;
                displayMode = "list";
                placement = "bottom";
                calcs = [ ];
              };
              tooltip.hideZeros = true;
            };
            overrides = [
              (viz.overrideByRegexp "/(?i)err/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "red";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)blocked/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "orange";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)cached/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "green";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)resolved/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "blue";
                  };
                }
              ])
            ];
            links = [
              (viz.dataLink {
                title = "Open the DNS dashboard";
                url = "/d/dns/dns?\${__url_time_range}";
              })
            ];
          })
        ]
        [ (viz.row "Everything else") ]
        [
          (viz.panel {
            title = "Dashboards";
            type = "dashlist";
            w = 8;
            h = 10;
            options.tags = [ "provisioned" ];
          })
          (viz.panel {
            title = "Endpoint availability";
            type = "state-timeline";
            w = 16;
            h = 10;
            description = "Up, down, and excused time for each endpoint.";
            expr = "min by (endpoint) (endpoint:probe_success_unexcused or on (endpoint, slo_class) (endpoint:excused * 2))";
            legend = "{{endpoint}}";
            mappings = [
              {
                type = "value";
                options = {
                  "0" = {
                    text = "Down";
                    color = "red";
                    index = 0;
                  };
                  "1" = {
                    text = "Up";
                    color = "green";
                    index = 1;
                  };
                  "2" = {
                    text = "Excused";
                    color = "blue";
                    index = 2;
                  };
                };
              }
            ];
            options = {
              perPage = 40;
              legend.showLegend = false;
            };
          })
        ]
      ];
    };

    "alerts.json" = viz.dashboard {
      uid = "alerts";
      title = "Alerts";
      tags = [
        "provisioned"
        "alerts"
      ];
      description = "Prometheus rules evaluate here and as the ALERTS series. Alertmanager delivers critical notifications to Telegram; warnings and exhausted SLO budgets remain non-paging. Ages and history describe Prometheus evaluator state, not durable incidents; missing samples and zero fallbacks do not confirm recovery.";
      from = "now-24h";
      rows = [
        [
          (viz.panel {
            title = "Alertmanager notification attempts / failures";
            description = "Notifications attempted and failed over 1h by integration. Attempts include failures; missing telemetry remains missing.";
            w = 24;
            h = 6;
            unit = viz.units.short;
            decimals = 0;
            targets = [
              {
                expr = ''sum by (integration) (increase(alertmanager_notifications_total{job="alertmanager"}[1h]))'';
                legend = "{{integration}} attempts";
              }
              {
                expr = ''sum by (integration) (increase(alertmanager_notifications_failed_total{job="alertmanager"}[1h]))'';
                legend = "{{integration}} failures";
              }
            ];
          })
        ]
        [ (viz.row "Right now") ]
        [
          (viz.panel {
            title = "Firing";
            type = "stat";
            w = 4;
            h = 6;
            # `or vector(0)` so a healthy fleet reads "0" rather than "No data".
            expr = ''count(ALERTS{alertstate="firing"}) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "area";
            };
          })
          (viz.panel {
            title = "Critical";
            type = "stat";
            w = 4;
            h = 6;
            expr = ''sum(ALERTS{alertstate="firing",severity="critical"}) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Warning";
            type = "stat";
            w = 4;
            h = 6;
            expr = ''sum(ALERTS{alertstate="firing",severity="warning"}) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Pending";
            type = "stat";
            w = 4;
            h = 6;
            description = "Alerts whose condition is true but whose `for` window has not elapsed yet.";
            expr = ''count(ALERTS{alertstate="pending"}) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "text"; }
              {
                color = "orange";
                value = 1;
              }
            ];
            options.graphMode = "none";
          })
          (viz.panel {
            title = "Longest evaluator age";
            type = "stat";
            w = 8;
            h = 6;
            description = "Maximum age since the stored activation timestamp among firing alerts. Includes pending/for time and may reset or be adjusted during state restoration or identity changes. Not incident or outage duration. Zero is the fallback when no matching firing state is returned.";
            # ALERTS_FOR_STATE carries no `alertstate` label, so an unqualified
            # `and` matches nothing at all; the label must be ignored.
            expr = ''max(time() - (ALERTS_FOR_STATE and ignoring(alertstate) ALERTS{alertstate="firing"})) or vector(0)'';
            unit = viz.units.duration;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 3600;
              }
              {
                color = "red";
                value = 86400;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
        ]
        [
          (viz.panel {
            title = "Firing alerts (evaluator age)";
            type = "table";
            w = 24;
            h = 11;
            description = "Firing alerts with matching evaluator activation timestamps. Evaluator age includes pending/for time and may reset or be adjusted when state changes. It is not incident or outage duration; an empty result does not confirm service health.";
            targets = [
              {
                expr = ''time() - (ALERTS_FOR_STATE and ignoring(alertstate) ALERTS{alertstate="firing"})'';
                instant = true;
                format = "table";
              }
            ];
            noValue = "—";
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    __name__ = true;
                    fstype = true;
                    device = true;
                    mountpoint = true;
                    alertstate = true;
                  };
                  indexByName = {
                    severity = 0;
                    alertname = 1;
                    endpoint = 2;
                    instance = 3;
                    Value = 4;
                  };
                  renameByName = {
                    alertname = "Alert";
                    severity = "Severity";
                    job = "Service";
                    instance = "Host";
                    endpoint = "Endpoint";
                    resolver = "Resolver";
                    scope = "Scope";
                    slo_class = "SLO class";
                    Value = "Evaluator age";
                  };
                };
              }
              {
                id = "sortBy";
                options = {
                  fields = { };
                  sort = [
                    {
                      field = "Evaluator age";
                      desc = true;
                    }
                  ];
                };
              }
            ];
            options.cellHeight = "sm";
            overrides = [
              {
                matcher = {
                  id = "byName";
                  options = "Severity";
                };
                properties = [
                  viz.pillCell
                  {
                    id = "custom.width";
                    value = 110;
                  }
                  {
                    id = "mappings";
                    value = [
                      {
                        type = "value";
                        options = {
                          critical = {
                            text = "critical";
                            color = "red";
                            index = 0;
                          };
                          warning = {
                            text = "warning";
                            color = "orange";
                            index = 1;
                          };
                        };
                      }
                    ];
                  }
                ];
              }
              {
                matcher = {
                  id = "byName";
                  options = "Evaluator age";
                };
                properties = [
                  {
                    id = "unit";
                    value = viz.units.duration;
                  }
                  {
                    id = "decimals";
                    value = 0;
                  }
                  {
                    id = "custom.width";
                    value = 160;
                  }
                  (viz.colorBackgroundCell { mode = "gradient"; })
                  {
                    id = "thresholds";
                    value = {
                      mode = "absolute";
                      steps = viz.thresholdSteps [
                        { color = "green"; }
                        {
                          color = "orange";
                          value = 3600;
                        }
                        {
                          color = "red";
                          value = 86400;
                        }
                      ];
                    };
                  }
                ];
              }
              {
                matcher = {
                  id = "byName";
                  options = "Endpoint";
                };
                properties = [
                  {
                    id = "links";
                    # Table columns are named after the `organize` rename, and
                    # a table's fields carry no label object, so the row is
                    # addressed through __data rather than __field.labels.
                    value = [
                      (viz.dataLink {
                        title = "Open the log explorer";
                        url = "/d/log-explorer/system-log-explorer?$${__url_time_range}";
                      })
                      (viz.dataLink {
                        title = "Open service health";
                        url = "/d/service-health/service-health?$${__url_time_range}";
                      })
                    ];
                  }
                ];
              }
            ];
          })
        ]
        [ (viz.row "Evaluator history") ]
        [
          (viz.panel {
            title = "Alert evaluator state over time";
            type = "state-timeline";
            w = 24;
            h = 14;
            description = "Retained pending/firing evaluator samples. A gap means no sample was returned, not confirmed recovery; staleness, rule or label changes, and evaluation or ingestion interruption can cause gaps.";
            # Encode the two states as distinct numbers so one series can carry
            # both pending and firing.
            targets = [
              {
                expr = ''
                  label_replace(ALERTS{alertstate="pending",job=~".+-node"} * 1, "host", "$1", "job", "(.+)-node")
                  or label_replace(ALERTS{alertstate="firing",job=~".+-node"} * 2, "host", "$1", "job", "(.+)-node")'';
                legend = "[{{severity}}] {{alertname}} {{host}}";
              }
              {
                expr = ''
                  (ALERTS{alertstate="pending",job!~".+-node"} * 1)
                  or (ALERTS{alertstate="firing",job!~".+-node"} * 2)'';
                legend = "[{{severity}}] {{alertname}} {{endpoint}}{{resolver}}{{job}}";
              }
            ];
            mappings = [
              {
                type = "value";
                options = {
                  "1" = {
                    text = "Pending";
                    color = "orange";
                    index = 0;
                  };
                  "2" = {
                    text = "Firing";
                    color = "red";
                    index = 1;
                  };
                };
              }
            ];
            noValue = "No evaluator sample";
            options = {
              connectNulls = false;
              perPage = 40;
              legend.showLegend = false;
            };
          })
        ]
        [
          (viz.panel {
            title = "Firing alert count over time";
            w = 12;
            h = 8;
            description = "Counts retained firing evaluator samples by severity. Missing samples or gaps do not confirm recovery.";
            expr = ''sum by (severity) (ALERTS{alertstate="firing"})'';
            legend = "{{severity}}";
            unit = viz.units.none;
            decimals = 0;
            custom = {
              fillOpacity = 50;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            overrides = [
              (viz.overrideByName "critical" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "red";
                  };
                }
              ])
              (viz.overrideByName "warning" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "orange";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Evaluator timestamp changes";
            type = "bargauge";
            w = 12;
            h = 8;
            description = "Changes to ALERTS_FOR_STATE activation timestamps. Can include reactivation or rebasing, excludes first observations and pending-to-firing when the timestamp is unchanged, and is not an incident count.";
            targets = [
              {
                expr = "topk(10, sum by (alertname) (changes(ALERTS_FOR_STATE[$__range])))";
                legend = "{{alertname}}";
                instant = true;
              }
            ];
            unit = viz.units.none;
            decimals = 0;
            color.mode = "continuous-YlRd";
          })
        ]
        [ (viz.row "Rule state from Prometheus") ]
        [
          (viz.panel {
            title = "Rules";
            type = "alertlist";
            w = 24;
            h = 14;
            description = "Read live from Prometheus's rules API. Namespaces show as Nix store paths because that is the rule file's location on disk.";
            options = {
              # This is the datasource *name*, not its uid: the panel filters
              # rules by `rule.dataSourceName`.
              datasource = "Prometheus";
              maxItems = 100;
              sortOrder = 3;
            };
          })
        ]
      ];
    };

    "nix-host-combined.json" = viz.dashboard {
      uid = "nix-host-combined";
      title = "Nix / Host Combined";
      tags = [
        "provisioned"
        "fleet"
      ];
      description = "Side-by-side health and resource use for link, iot, and marin. Open a host from the summary for detailed drill-down.";
      rows = [
        [ (viz.row "Fleet summary") ]
        [
          (viz.panel {
            title = "NixOS hosts";
            type = "table";
            w = 24;
            h = 10;
            description = "One row per configured node exporter. DOWN is a failed scrape; NO DATA means the target is missing from Prometheus. Host uptime is time since boot, not service availability or incident duration.";
            links = [
              (viz.dataLink {
                title = "Open host details";
                url = "/d/fleet/fleet?var-node=\${__data.fields[\"Host\"]}&\${__url_time_range}";
              })
            ];
            targets = [
              {
                expr = hostExporterStatus;
                instant = true;
                format = "table";
              }
              {
                expr = "max by (instance) (node_time_seconds{${hostJobSelector}} - node_boot_time_seconds{${hostJobSelector}})";
                instant = true;
                format = "table";
              }
              {
                expr = ''100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{${hostJobSelector},mode="idle"}[$__rate_interval])))'';
                instant = true;
                format = "table";
              }
              {
                expr = "100 * clamp_min(1 - (max by (instance) (node_memory_MemAvailable_bytes{${hostJobSelector}}) / max by (instance) (node_memory_MemTotal_bytes{${hostJobSelector}})), 0)";
                instant = true;
                format = "table";
              }
              {
                expr = ''100 * max by (instance) (1 - (node_filesystem_avail_bytes{${hostJobSelector},mountpoint="/"} / node_filesystem_size_bytes{${hostJobSelector},mountpoint="/"}))'';
                instant = true;
                format = "table";
              }
              {
                expr = ''max by (instance) (node_systemd_units{${hostJobSelector},state="failed"})'';
                instant = true;
                format = "table";
              }
            ];
            transformations = [
              {
                id = "joinByField";
                options = {
                  byField = "instance";
                  mode = "outerTabular";
                };
              }
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    "Time 1" = true;
                    "Time 2" = true;
                    "Time 3" = true;
                    "Time 4" = true;
                    "Time 5" = true;
                    "Time 6" = true;
                    __name__ = true;
                    "__name__ 1" = true;
                    "__name__ 2" = true;
                    "__name__ 3" = true;
                    "__name__ 4" = true;
                    "__name__ 5" = true;
                    "__name__ 6" = true;
                    "instance 1" = true;
                    "instance 2" = true;
                    "instance 3" = true;
                    "instance 4" = true;
                    "instance 5" = true;
                    "instance 6" = true;
                  };
                  renameByName = {
                    instance = "Host";
                    "Value #A" = "Exporter";
                    "Value #B" = "Host uptime";
                    "Value #C" = "CPU";
                    "Value #D" = "Memory";
                    "Value #E" = "Root filesystem";
                    "Value #F" = "Failed units";
                  };
                };
              }
            ];
            options.sortBy = [
              {
                displayName = "Host";
                desc = false;
              }
            ];
            overrides = [
              (viz.overrideByName "Host" [
                {
                  id = "custom.width";
                  value = 140;
                }
              ])
              (viz.overrideByName "Exporter" [
                {
                  id = "mappings";
                  value = hostStatusMappings;
                }
                (viz.colorBackgroundCell { })
                {
                  id = "custom.width";
                  value = 110;
                }
              ])
              (viz.overrideByName "Host uptime" [
                {
                  id = "unit";
                  value = viz.units.duration;
                }
                {
                  id = "decimals";
                  value = 0;
                }
                {
                  id = "custom.width";
                  value = 140;
                }
              ])
              (viz.overrideByName "CPU" [
                {
                  id = "unit";
                  value = viz.units.percent;
                }
                {
                  id = "decimals";
                  value = 1;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 100;
                }
                (viz.gaugeCell { })
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "orange";
                        value = 85;
                      }
                      {
                        color = "red";
                        value = 95;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "Memory" [
                {
                  id = "unit";
                  value = viz.units.percent;
                }
                {
                  id = "decimals";
                  value = 1;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 100;
                }
                (viz.gaugeCell { })
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "orange";
                        value = 80;
                      }
                      {
                        color = "red";
                        value = 90;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "Root filesystem" [
                {
                  id = "unit";
                  value = viz.units.percent;
                }
                {
                  id = "decimals";
                  value = 1;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 100;
                }
                (viz.gaugeCell { })
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "orange";
                        value = 80;
                      }
                      {
                        color = "red";
                        value = 90;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "Failed units" [
                {
                  id = "unit";
                  value = viz.units.none;
                }
                {
                  id = "decimals";
                  value = 0;
                }
                (viz.colorBackgroundCell { })
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "red";
                        value = 1;
                      }
                    ];
                  };
                }
              ])
            ];
          })
        ]
        [ (viz.row "Fleet history") ]
        [
          (viz.panel {
            title = "Availability by host";
            type = "status-history";
            w = 24;
            h = 7;
            expr = hostExporterStatus;
            legend = "{{instance}}";
            # Status history only needs enough buckets to show transitions.
            # Let Grafana scale the Prometheus step with the selected range
            # instead of returning every scrape and exceeding its point cap.
            maxDataPoints = 120;
            mappings = hostStatusMappings;
            options.legend.showLegend = false;
          })
        ]
        [
          (viz.panel {
            title = "CPU and memory utilization";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''100 * (1 - avg by (instance) (rate(node_cpu_seconds_total{${hostJobSelector},mode="idle"}[$__rate_interval])))'';
                legend = "{{instance}} CPU";
              }
              {
                expr = "100 * clamp_min(1 - (max by (instance) (node_memory_MemAvailable_bytes{${hostJobSelector}}) / max by (instance) (node_memory_MemTotal_bytes{${hostJobSelector}})), 0)";
                legend = "{{instance}} memory";
              }
            ];
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 1;
            custom.fillOpacity = 20;
          })
          (viz.panel {
            title = "Root filesystem and normalized load";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''100 * max by (instance) (1 - (node_filesystem_avail_bytes{${hostJobSelector},mountpoint="/"} / node_filesystem_size_bytes{${hostJobSelector},mountpoint="/"}))'';
                legend = "{{instance}} root";
              }
              {
                expr = ''100 * max by (instance) (node_load1{${hostJobSelector}}) / count by (instance) (node_cpu_seconds_total{${hostJobSelector},mode="idle"})'';
                legend = "{{instance}} load / cores";
              }
            ];
            unit = viz.units.percent;
            min = 0;
            decimals = 1;
            custom.fillOpacity = 20;
          })
        ]
        [
          (viz.panel {
            title = "Aggregate network throughput";
            w = 12;
            h = 8;
            targets = [
              {
                expr = "sum by (instance) (rate(node_network_receive_bytes_total{${hostJobSelector},${realInterfaces}}[$__rate_interval])) * 8";
                legend = "{{instance}} receive";
              }
              {
                expr = "sum by (instance) (rate(node_network_transmit_bytes_total{${hostJobSelector},${realInterfaces}}[$__rate_interval])) * 8";
                legend = "{{instance}} transmit";
              }
            ];
            unit = viz.units.bitsPerSecond;
            min = 0;
            custom.fillOpacity = 20;
          })
          (viz.panel {
            title = "Aggregate disk throughput";
            w = 12;
            h = 8;
            targets = [
              {
                expr = "sum by (instance) (rate(node_disk_read_bytes_total{${hostJobSelector},${wholeDisks}}[$__rate_interval]))";
                legend = "{{instance}} read";
              }
              {
                expr = "sum by (instance) (rate(node_disk_written_bytes_total{${hostJobSelector},${wholeDisks}}[$__rate_interval]))";
                legend = "{{instance}} write";
              }
            ];
            unit = viz.units.bytesPerSecond;
            min = 0;
            custom.fillOpacity = 20;
          })
        ]
        [
          (viz.panel {
            title = "Failed systemd units by host";
            w = 24;
            h = 7;
            expr = ''max by (instance) (node_systemd_units{${hostJobSelector},state="failed"})'';
            legend = "{{instance}}";
            unit = viz.units.none;
            min = 0;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            custom.fillOpacity = 20;
          })
        ]
      ];
    };

    "fleet.json" = viz.dashboard {
      uid = "fleet";
      title = "Fleet / NixOS hosts";
      tags = [
        "provisioned"
        "fleet"
      ];
      description = "Host health for the registered node exporters. Use the host filter to inspect one at a time.";
      templating.list = [
        {
          name = "node";
          label = "Host";
          type = "query";
          datasource = {
            type = "prometheus";
            uid = "prometheus";
          };
          query = "label_values(node_uname_info{${hostJobSelector}}, instance)";
          definition = "label_values(node_uname_info{${hostJobSelector}}, instance)";
          refresh = 1;
          sort = 1;
          multi = false;
          includeAll = false;
          current = {
            selected = true;
            text = "link";
            value = "link";
          };
          options = [ ];
        }
      ];
      rows = [
        [ (viz.row "At a glance") ]
        [
          (viz.panel {
            title = "CPU busy";
            type = "gauge";
            w = 4;
            h = 7;
            # avg() over the idle series normalises across cores without a
            # separate core-count divisor.
            expr = ''100 * (1 - avg(rate(node_cpu_seconds_total{instance="$node",mode="idle"}[$__rate_interval])))'';
            legend = "$node";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 1;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 85;
              }
              {
                color = "red";
                value = 95;
              }
            ];
            # Grafana 13 renders this as a ring of discrete segments
            # with an inline sparkline under the value, instead of a
            # single solid arc.
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Memory used";
            type = "gauge";
            w = 4;
            h = 7;
            # MemAvailable, not MemFree: page cache is reclaimable and
            # counting it as "used" makes every Linux box look full.
            expr = ''clamp_min((1 - (node_memory_MemAvailable_bytes{instance="$node"} / node_memory_MemTotal_bytes{instance="$node"})) * 100, 0)'';
            legend = "$node";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 1;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 80;
              }
              {
                color = "red";
                value = 90;
              }
            ];
            # Grafana 13 renders this as a ring of discrete segments
            # with an inline sparkline under the value, instead of a
            # single solid arc.
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Root filesystem";
            type = "gauge";
            w = 4;
            h = 7;
            description = "Root filesystem use on the selected NixOS host.";
            expr = ''(1 - (node_filesystem_avail_bytes{instance="$node",mountpoint="/"} / node_filesystem_size_bytes{instance="$node",mountpoint="/"})) * 100'';
            legend = "$node";
            unit = viz.units.percent;
            min = 0;
            max = 100;
            decimals = 1;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 80;
              }
              {
                color = "red";
                value = 90;
              }
            ];
            # Grafana 13 renders this as a ring of discrete segments
            # with an inline sparkline under the value, instead of a
            # single solid arc.
            options = viz.gaugePresets.segmented;
          })
          (viz.panel {
            title = "Host uptime";
            type = "stat";
            w = 4;
            h = 7;
            description = "Time since the selected host booted, not service availability or incident duration.";
            expr = ''node_time_seconds{instance="$node"} - node_boot_time_seconds{instance="$node"}'';
            legend = "$node";
            unit = viz.units.duration;
            thresholds = [ { color = "text"; } ];
            options = {
              graphMode = "none";
              colorMode = "none";
            };
          })
          (viz.panel {
            title = "Failed units";
            type = "stat";
            w = 4;
            h = 7;
            expr = ''node_systemd_units{instance="$node",state="failed"}'';
            legend = "$node";
            unit = viz.units.none;
            decimals = 0;
            noValue = "0";
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Scrape targets down";
            type = "stat";
            w = 4;
            h = 7;
            # `up` has 37 series; a bare stat of it rendered 37 anonymous
            # "1"s. The count of failures is the number worth showing.
            expr = ''count(up{instance="$node",job=~"${nodeJobRegex}"} == 0) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
        ]
        [
          (viz.panel {
            title = "Scrape targets";
            type = "table";
            w = 24;
            h = 8;
            targets = [
              {
                expr = ''up{instance="$node",job=~"${nodeJobRegex}"}'';
                instant = true;
                format = "table";
              }
              {
                expr = ''scrape_duration_seconds{instance="$node",job=~"${nodeJobRegex}"}'';
                instant = true;
                format = "table";
              }
              {
                expr = ''scrape_samples_scraped{instance="$node",job=~"${nodeJobRegex}"}'';
                instant = true;
                format = "table";
              }
            ];
            transformations = [
              {
                id = "joinByField";
                options = {
                  byField = "instance";
                  mode = "outerTabular";
                };
              }
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    "Time 1" = true;
                    "Time 2" = true;
                    "Time 3" = true;
                    __name__ = true;
                    "__name__ 1" = true;
                    "__name__ 2" = true;
                    "__name__ 3" = true;
                    job = true;
                    "job 1" = true;
                    "job 2" = true;
                    "job 3" = true;
                    endpoint = true;
                    scope = true;
                    slo_class = true;
                  };
                  renameByName = {
                    instance = "Host";
                    "Value #A" = "Up";
                    "Value #B" = "Scrape duration";
                    "Value #C" = "Samples";
                  };
                };
              }
            ];
            options.sortBy = [
              {
                displayName = "Up";
                desc = false;
              }
            ];
            overrides = [
              (viz.overrideByName "Up" [
                {
                  id = "mappings";
                  value = viz.boolMapping { };
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "color-background";
                    mode = "basic";
                  };
                }
                {
                  id = "custom.width";
                  value = 90;
                }
              ])
              (viz.overrideByName "Scrape duration" [
                {
                  id = "unit";
                  value = viz.units.seconds;
                }
                {
                  id = "decimals";
                  value = 3;
                }
              ])
              (viz.overrideByName "Samples" [
                {
                  id = "unit";
                  value = viz.units.short;
                }
              ])
            ];
          })
        ]
        [ (viz.row "CPU, memory and load") ]
        [
          (viz.panel {
            title = "CPU by mode";
            w = 12;
            h = 8;
            targets =
              map
                (mode: {
                  expr = ''sum(rate(node_cpu_seconds_total{instance="$node",mode="${mode}"}[$__rate_interval])) / scalar(count(count(node_cpu_seconds_total{instance="$node"}) by (cpu)))'';
                  legend = mode;
                })
                [
                  "system"
                  "user"
                  "nice"
                  "iowait"
                  "irq"
                  "softirq"
                  "steal"
                  "idle"
                ];
            # Percent stacking normalises the modes to fill the axis, which
            # is why `idle` belongs in the stack rather than being filtered.
            unit = viz.units.percentunit;
            min = 0;
            custom = {
              fillOpacity = 70;
              lineWidth = 0;
              stacking = {
                mode = "percent";
                group = "A";
              };
            };
            options.legend.calcs = [
              "mean"
              "max"
            ];
          })
          (viz.panel {
            title = "Memory";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''node_memory_MemTotal_bytes{instance="$node"}'';
                legend = "Total";
              }
              {
                expr = ''node_memory_MemTotal_bytes{instance="$node"} - node_memory_MemFree_bytes{instance="$node"} - (node_memory_Cached_bytes{instance="$node"} + node_memory_Buffers_bytes{instance="$node"} + node_memory_SReclaimable_bytes{instance="$node"})'';
                legend = "Used";
              }
              {
                expr = ''node_memory_Cached_bytes{instance="$node"} + node_memory_Buffers_bytes{instance="$node"} + node_memory_SReclaimable_bytes{instance="$node"}'';
                legend = "Cache + buffers";
              }
              {
                expr = ''node_memory_MemFree_bytes{instance="$node"}'';
                legend = "Free";
              }
              {
                expr = ''node_memory_SwapTotal_bytes{instance="$node"} - node_memory_SwapFree_bytes{instance="$node"}'';
                legend = "Swap used";
              }
            ];
            unit = viz.units.bytes;
            min = 0;
            custom = {
              fillOpacity = 40;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            overrides = [
              # Total is a ceiling line, not another slice of the stack.
              (viz.overrideByName "Total" [
                {
                  id = "custom.fillOpacity";
                  value = 0;
                }
                {
                  id = "custom.stacking";
                  value = {
                    mode = "normal";
                    group = false;
                  };
                }
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "#E0F9D7";
                  };
                }
              ])
            ];
          })
        ]
        [
          (viz.panel {
            title = "Load average";
            w = 12;
            h = 7;
            targets = [
              {
                expr = ''node_load1{instance="$node"}'';
                legend = "1m";
              }
              {
                expr = ''node_load5{instance="$node"}'';
                legend = "5m";
              }
              {
                expr = ''node_load15{instance="$node"}'';
                legend = "15m";
              }
              {
                expr = ''count(count(node_cpu_seconds_total{instance="$node"}) by (cpu))'';
                legend = "Cores";
              }
            ];
            # Load is dimensionless, so it gets `short`, not a percentage.
            unit = viz.units.short;
            min = 0;
            custom.fillOpacity = 20;
            overrides = [
              # The core count is the line load should be compared against.
              (viz.overrideByName "Cores" [
                {
                  id = "custom.fillOpacity";
                  value = 0;
                }
                {
                  id = "custom.lineStyle";
                  value = {
                    fill = "dash";
                    dash = [
                      10
                      10
                    ];
                  };
                }
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "dark-red";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Temperatures";
            w = 12;
            h = 7;
            expr = ''node_hwmon_temp_celsius{instance="$node"}'';
            legend = "{{chip}} / {{sensor}}";
            unit = viz.units.celsius;
            custom.fillOpacity = 0;
            options.legend.placement = "right";
          })
        ]
        [ (viz.row "Storage and network") ]
        [
          (viz.panel {
            title = "Filesystem used";
            type = "bargauge";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''1 - (node_filesystem_avail_bytes{instance="$node",${realFilesystems}} / node_filesystem_size_bytes{instance="$node",${realFilesystems}})'';
                legend = "{{mountpoint}}";
                instant = true;
              }
            ];
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.8;
              }
              {
                color = "red";
                value = 0.9;
              }
            ];
            options.displayMode = "lcd";
          })
          (viz.panel {
            title = "Filesystem free";
            w = 12;
            h = 8;
            expr = ''node_filesystem_avail_bytes{instance="$node",${realFilesystems}}'';
            legend = "{{mountpoint}}";
            unit = viz.units.bytes;
            min = 0;
            custom.fillOpacity = 20;
          })
        ]
        [
          (viz.panel {
            title = "Disk throughput";
            w = 12;
            h = 7;
            targets = [
              {
                expr = ''rate(node_disk_read_bytes_total{instance="$node",${wholeDisks}}[$__rate_interval])'';
                legend = "{{device}} read";
              }
              {
                expr = ''rate(node_disk_written_bytes_total{instance="$node",${wholeDisks}}[$__rate_interval])'';
                legend = "{{device}} write";
              }
            ];
            unit = viz.units.bytesPerSecond;
            custom = {
              fillOpacity = 30;
              axisLabel = "read (-) / write (+)";
            };
            overrides = [ (viz.negativeY "/read/") ];
          })
          (viz.panel {
            title = "Network throughput";
            w = 12;
            h = 7;
            targets = [
              {
                # The `* 8` is what makes the `bps` bit-rate unit correct.
                expr = ''rate(node_network_receive_bytes_total{instance="$node",${realInterfaces}}[$__rate_interval]) * 8'';
                legend = "{{device}} in";
              }
              {
                expr = ''rate(node_network_transmit_bytes_total{instance="$node",${realInterfaces}}[$__rate_interval]) * 8'';
                legend = "{{device}} out";
              }
            ];
            unit = viz.units.bitsPerSecond;
            custom = {
              fillOpacity = 30;
              axisLabel = "out (-) / in (+)";
            };
            overrides = [ (viz.negativeY "/out/") ];
          })
        ]
        [
          (viz.panel {
            title = "Disk IOPS";
            w = 8;
            h = 7;
            targets = [
              {
                expr = ''rate(node_disk_reads_completed_total{instance="$node",${wholeDisks}}[$__rate_interval])'';
                legend = "{{device}} read";
              }
              {
                expr = ''rate(node_disk_writes_completed_total{instance="$node",${wholeDisks}}[$__rate_interval])'';
                legend = "{{device}} write";
              }
            ];
            unit = viz.units.iops;
            custom.axisLabel = "read (-) / write (+)";
            overrides = [ (viz.negativeY "/read/") ];
          })
          (viz.panel {
            title = "Disk busy";
            w = 8;
            h = 7;
            expr = ''rate(node_disk_io_time_seconds_total{instance="$node",${wholeDisks}}[$__rate_interval])'';
            legend = "{{device}}";
            unit = viz.units.percentunit;
            min = 0;
            custom.fillOpacity = 20;
          })
          (viz.panel {
            title = "Pressure stall";
            w = 8;
            h = 7;
            description = "Share of wall-clock time tasks spent stalled waiting for CPU, memory or IO.";
            targets = [
              {
                expr = ''rate(node_pressure_cpu_waiting_seconds_total{instance="$node"}[$__rate_interval])'';
                legend = "CPU";
              }
              {
                expr = ''rate(node_pressure_memory_waiting_seconds_total{instance="$node"}[$__rate_interval])'';
                legend = "Memory";
              }
              {
                expr = ''rate(node_pressure_io_waiting_seconds_total{instance="$node"}[$__rate_interval])'';
                legend = "IO";
              }
            ];
            unit = viz.units.percentunit;
            min = 0;
            custom.fillOpacity = 20;
          })
        ]
        [ (viz.row "Systemd and services") ]
        [
          (viz.panel {
            title = "Unit states";
            w = 12;
            h = 7;
            targets =
              map
                (state: {
                  expr = ''node_systemd_units{instance="$node",state="${state}"}'';
                  legend = state;
                })
                [
                  "active"
                  "activating"
                  "deactivating"
                  "inactive"
                  "failed"
                ];
            unit = viz.units.short;
            decimals = 0;
            custom = {
              fillOpacity = 60;
              lineWidth = 0;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            overrides = [
              (viz.overrideByName "failed" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "#F2495C";
                  };
                }
              ])
              (viz.overrideByName "active" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "#73BF69";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Failed units";
            type = "table";
            w = 12;
            h = 7;
            targets = [
              {
                expr = ''node_systemd_unit_state{${hostJobSelector},state="failed"} == 1'';
                instant = true;
                format = "table";
              }
            ];
            noValue = "No failed units.";
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    __name__ = true;
                    instance = true;
                    job = true;
                    state = true;
                    type = true;
                    Value = true;
                  };
                  renameByName.name = "Unit";
                };
              }
            ];
          })
        ]
        [
          (viz.panel {
            title = "OpenClaw gateway";
            type = "state-timeline";
            w = 12;
            h = 6;
            expr = ''openclaw_gateway_active{instance="link"}'';
            legend = "gateway";
            mappings = viz.boolMapping {
              falseText = "INACTIVE";
              trueText = "ACTIVE";
            };
            options.legend.showLegend = false;
          })
          (viz.panel {
            title = "OpenClaw resources";
            w = 12;
            h = 6;
            targets = [
              {
                expr = ''openclaw_gateway_memory_bytes{instance="link"}'';
                legend = "Memory";
              }
              {
                expr = ''rate(openclaw_gateway_cpu_seconds_total{instance="link"}[$__rate_interval])'';
                legend = "CPU";
              }
              {
                expr = ''openclaw_gateway_restarts_total{instance="link"}'';
                legend = "Restarts";
              }
            ];
            unit = viz.units.bytes;
            overrides = [
              (viz.overrideByName "CPU" [
                {
                  id = "unit";
                  value = viz.units.percentunit;
                }
                {
                  id = "custom.axisPlacement";
                  value = "right";
                }
              ])
              (viz.overrideByName "Restarts" [
                {
                  id = "unit";
                  value = viz.units.none;
                }
                {
                  id = "custom.axisPlacement";
                  value = "hidden";
                }
              ])
            ];
          })
        ]
      ];
    };

    "service-health.json" = viz.dashboard {
      uid = "service-health";
      title = "Service health";
      tags = [
        "provisioned"
        "health"
      ];
      description = "Every probed endpoint: is it up, how fast, and when did it last break?";
      rows = [
        [ (viz.row "Endpoints") ]
        [
          (viz.panel {
            title = "Endpoints up";
            type = "stat";
            w = 4;
            h = 6;
            expr = "sum(min by (endpoint) (probe_success{${sloProbeSelector}})) / count(min by (endpoint) (probe_success{${sloProbeSelector}}))";
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.999;
              }
              {
                color = "green";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "area";
            };
          })
          (viz.panel {
            title = "Endpoints down";
            type = "stat";
            w = 4;
            h = 6;
            expr = "count(min by (endpoint) (probe_success{${sloProbeSelector}}) == 0) or vector(0)";
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Slowest probe";
            type = "stat";
            w = 4;
            h = 6;
            expr = "max(probe_duration_seconds{${sloProbeSelector}})";
            legend = "slowest";
            unit = viz.units.seconds;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = observability.slo.latencySeconds.internal;
              }
              {
                color = "red";
                value = observability.slo.latencySeconds.public;
              }
            ];
          })
          (viz.panel {
            title = "Nearest certificate expiry";
            type = "stat";
            w = 6;
            h = 6;
            expr = "min(probe_ssl_earliest_cert_expiry{${sloProbeSelector}} - time())";
            unit = viz.units.duration;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 7 * 24 * 3600;
              }
              {
                color = "green";
                value = 21 * 24 * 3600;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Probes configured";
            type = "stat";
            w = 6;
            h = 6;
            targets = [
              {
                expr = ''count(count by (endpoint) (probe_success{${sloProbeSelector},scope="internal"}))'';
                legend = "Internal";
              }
            ]
            ++ lib.optional (!localCutover) {
              expr = ''count(count by (endpoint) (probe_success{${sloProbeSelector},scope="private"}))'';
              legend = "Private (TLS)";
            };
            unit = viz.units.none;
            decimals = 0;
            thresholds = [ { color = "text"; } ];
            options = {
              graphMode = "none";
              colorMode = "none";
              textMode = "value_and_name";
              orientation = "horizontal";
            };
          })
        ]
        [
          (viz.panel {
            title = "Endpoint status";
            type = "table";
            w = 24;
            h = 12;
            description = "One row per logical endpoint. Resolver-level probes are collapsed to their worst result.";
            targets = [
              {
                expr = "min by (endpoint) (probe_success{${sloProbeSelector}})";
                instant = true;
                format = "table";
              }
              {
                expr = "min by (endpoint) (avg_over_time(probe_success{${sloProbeSelector}}[$__range]))";
                instant = true;
                format = "table";
              }
              {
                expr = "max by (endpoint) (probe_duration_seconds{${sloProbeSelector}})";
                instant = true;
                format = "table";
              }
              {
                expr = "max by (endpoint) (probe_http_status_code{${sloProbeSelector}})";
                instant = true;
                format = "table";
              }
              {
                expr = "min by (endpoint) (probe_ssl_earliest_cert_expiry{${sloProbeSelector}}) - time()";
                instant = true;
                format = "table";
              }
            ];
            transformations = [
              {
                id = "joinByField";
                options = {
                  byField = "endpoint";
                  mode = "outerTabular";
                };
              }
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    "Time 1" = true;
                    "Time 2" = true;
                    "Time 3" = true;
                    "Time 4" = true;
                    "Time 5" = true;
                    __name__ = true;
                    "__name__ 1" = true;
                    "__name__ 2" = true;
                    "__name__ 3" = true;
                    "__name__ 4" = true;
                    "__name__ 5" = true;
                  };
                  renameByName = {
                    endpoint = "Endpoint";
                    "Value #A" = "Status";
                    "Value #B" = "Uptime (range)";
                    "Value #C" = "Latency";
                    "Value #D" = "HTTP";
                    "Value #E" = "Cert expires";
                  };
                };
              }
            ];
            options = {
              cellHeight = "sm";
              sortBy = [
                {
                  displayName = "Status";
                  desc = false;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Status" [
                {
                  id = "mappings";
                  value = viz.boolMapping { };
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "color-background";
                    mode = "basic";
                    # Tint the whole row, so a broken endpoint is
                    # unmissable rather than one red square.
                    applyToRow = true;
                  };
                }
                {
                  id = "custom.width";
                  value = 90;
                }
              ])
              (viz.overrideByName "Uptime (range)" [
                {
                  id = "unit";
                  value = viz.units.percentunit;
                }
                {
                  id = "decimals";
                  value = 3;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 1;
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "gauge";
                    mode = "gradient";
                  };
                }
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "red"; }
                      {
                        color = "orange";
                        value = 0.9;
                      }
                      {
                        color = "yellow";
                        value = observability.slo.availability;
                      }
                      {
                        color = "green";
                        value = 0.999;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "Latency" [
                {
                  id = "unit";
                  value = viz.units.seconds;
                }
                {
                  id = "decimals";
                  value = 3;
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "color-text";
                  };
                }
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "orange";
                        value = observability.slo.latencySeconds.internal;
                      }
                      {
                        color = "red";
                        value = observability.slo.latencySeconds.public;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "HTTP" [
                {
                  id = "unit";
                  value = viz.units.none;
                }
                {
                  id = "decimals";
                  value = 0;
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "color-text";
                  };
                }
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "text"; }
                      {
                        color = "green";
                        value = 200;
                      }
                      {
                        color = "yellow";
                        value = 300;
                      }
                      {
                        color = "orange";
                        value = 400;
                      }
                      {
                        color = "red";
                        value = 500;
                      }
                    ];
                  };
                }
              ])
              (viz.overrideByName "Cert expires" [
                {
                  id = "unit";
                  value = viz.units.duration;
                }
                {
                  id = "custom.cellOptions";
                  value = {
                    type = "color-text";
                  };
                }
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "red"; }
                      {
                        color = "orange";
                        value = 7 * 24 * 3600;
                      }
                      {
                        color = "green";
                        value = 21 * 24 * 3600;
                      }
                    ];
                  };
                }
              ])
            ];
          })
        ]
        [
          (viz.panel {
            title = "Availability timeline";
            type = "state-timeline";
            w = 24;
            h = 14;
            description = "Green bands are healthy runs, red marks outages, and blue marks excused time.";
            expr = "min by (endpoint) (endpoint:probe_success_unexcused or on (endpoint, slo_class) (endpoint:excused * 2))";
            legend = "{{endpoint}}";
            mappings = [
              {
                type = "value";
                options = {
                  "0" = {
                    text = "Down";
                    color = "red";
                    index = 0;
                  };
                  "1" = {
                    text = "Up";
                    color = "green";
                    index = 1;
                  };
                  "2" = {
                    text = "Excused";
                    color = "blue";
                    index = 2;
                  };
                };
              }
            ];
            options = {
              # 29 probe series would otherwise paginate at Grafana's
              # default of 20 rows.
              perPage = 40;
              legend.showLegend = false;
            };
          })
        ]
        [ (viz.row "Latency") ]
        [
          (viz.panel {
            title = "Probe duration";
            w = 12;
            h = 8;
            expr = "max by (endpoint) (probe_duration_seconds{${sloProbeSelector}})";
            legend = "{{endpoint}}";
            unit = viz.units.seconds;
            min = 0;
            custom.fillOpacity = 0;
            options.legend.placement = "right";
            links = [
              (viz.dataLink {
                title = "Logs around this window";
                url = "/d/log-explorer/system-log-explorer?\${__url_time_range}";
              })
              (viz.dataLink {
                title = "Rolling SLO for this endpoint";
                url = "/d/rolling-slo/rolling-slo-error-budget?\${__url_time_range}";
              })
            ];
          })
          (viz.panel {
            title = "Where the time goes";
            w = 12;
            h = 8;
            description = "HTTP phases are additive, so stacking them shows the total and the split at once.";
            expr = "avg by (phase) (probe_http_duration_seconds{${sloProbeSelector}})";
            legend = "{{phase}}";
            unit = viz.units.seconds;
            min = 0;
            custom = {
              fillOpacity = 60;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
          })
        ]
        [
          (viz.panel {
            title = "Latency against availability";
            type = "xychart";
            w = 12;
            h = 10;
            description = "One point per probe over the ${observability.slo.window} window. Bottom-right is healthy; anything drifting left or down is slow, flaky, or both.";
            targets = [
              {
                expr = "max by (endpoint) (endpoint:latency_p95_7d)";
                instant = true;
                format = "table";
              }
              {
                expr = "min by (endpoint) (endpoint:availability_7d)";
                instant = true;
                format = "table";
              }
            ];
            transformations = [
              # The Time columns would collide on the join and confuse the
              # axis matchers, so drop them first.
              {
                id = "organize";
                options = {
                  excludeByName = {
                    Time = true;
                    __name__ = true;
                    job = true;
                    slo_class = true;
                  };
                  indexByName = { };
                  renameByName = { };
                };
              }
              {
                id = "joinByField";
                options = {
                  byField = "endpoint";
                  mode = "outerTabular";
                };
              }
              {
                id = "organize";
                options = {
                  excludeByName = { };
                  indexByName = { };
                  renameByName = {
                    "Value #A" = "p95 latency";
                    "Value #B" = "availability";
                  };
                };
              }
            ];
            unit = viz.units.percentunit;
            color.mode = "continuous-RdYlGr";
            custom = {
              pointSize.fixed = 9;
              axisSoftMin = 0;
            };
            options = {
              mapping = "manual";
              series = [
                {
                  name.fixed = "Probes";
                  frame.matcher = {
                    id = "byIndex";
                    options = 0;
                  };
                  x.matcher = {
                    id = "byName";
                    options = "p95 latency";
                  };
                  y.matcher = {
                    id = "byName";
                    options = "availability";
                  };
                  # Colour and size matchers only bind to numeric fields, so
                  # the availability column doubles as the colour ramp.
                  color.matcher = {
                    id = "byName";
                    options = "availability";
                  };
                }
              ];
            };
            overrides = [
              (viz.overrideByName "p95 latency" [
                {
                  id = "unit";
                  value = viz.units.seconds;
                }
              ])
            ];
          })
          (viz.panel {
            title = "Probe duration distribution";
            type = "histogram";
            w = 12;
            h = 10;
            description = "How probe latency is actually distributed, rather than just its average. Scaled to milliseconds because the bucket size is an integer.";
            # The panel buckets raw values client-side, so it wants the plain
            # series rather than a pre-bucketed histogram.
            expr = "max by (endpoint) (probe_duration_seconds{${sloProbeSelector}}) * 1000";
            legend = "{{endpoint}}";
            unit = viz.units.milliseconds;
            custom = {
              fillOpacity = 70;
              gradientMode = "opacity";
            };
            options.bucketCount = 40;
          })
        ]
        [ (viz.row "TLS") ]
        [
          (viz.panel {
            title = "Certificate lifetime remaining";
            type = "bargauge";
            w = 12;
            h = 8;
            targets = [
              {
                expr = "(min by (endpoint) (probe_ssl_earliest_cert_expiry{${sloProbeSelector}}) - time()) / 86400";
                legend = "{{endpoint}}";
                instant = true;
              }
            ];
            unit = "d";
            min = 0;
            max = 90;
            decimals = 0;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 7;
              }
              {
                color = "yellow";
                value = 21;
              }
              {
                color = "green";
                value = 30;
              }
            ];
            options.displayMode = "lcd";
          })
          (viz.panel {
            title = "Certificate expiry over time";
            w = 12;
            h = 8;
            expr = "(min by (endpoint) (probe_ssl_earliest_cert_expiry{${sloProbeSelector}}) - time()) / 86400";
            legend = "{{endpoint}}";
            unit = "d";
            min = 0;
            custom = {
              fillOpacity = 0;
              thresholdsStyle.mode = "dashed";
            };
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 21;
              }
            ];
            color.mode = "palette-classic";
            options.legend.placement = "right";
          })
        ]
      ];
    };

    "rolling-slo.json" = viz.dashboard {
      uid = "rolling-slo";
      title = "Rolling SLO / error budget";
      tags = [
        "provisioned"
        "slo"
      ];
      description = "${observability.slo.window} rolling availability against a ${toString sloTargetPercent}% target.";
      from = "now-7d";
      rows = [
        [ (viz.row "Error budget") ]
        [
          (viz.panel {
            title = "Worst error budget";
            type = "stat";
            w = 6;
            h = 6;
            expr = "min(endpoint:error_budget_remaining_7d)";
            unit = viz.units.percentunit;
            max = 1;
            decimals = 1;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.25;
              }
              {
                color = "green";
                value = 0.5;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "area";
            };
          })
          (viz.panel {
            title = "Endpoints breaching target";
            type = "stat";
            w = 6;
            h = 6;
            expr = "count(endpoint:error_budget_remaining_7d < 0) or vector(0)";
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Fleet availability";
            type = "stat";
            w = 6;
            h = 6;
            expr = "avg(endpoint:availability_7d)";
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 3;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.9;
              }
              {
                color = "yellow";
                value = observability.slo.availability;
              }
              {
                color = "green";
                value = 0.999;
              }
            ];
            options.colorMode = "background";
          })
          (viz.panel {
            title = "Worst p95 latency";
            type = "stat";
            w = 6;
            h = 6;
            expr = "max(endpoint:latency_p95_7d)";
            unit = viz.units.seconds;
            decimals = 3;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = observability.slo.latencySeconds.internal;
              }
              {
                color = "red";
                value = observability.slo.latencySeconds.public;
              }
            ];
            options.colorMode = "background";
          })
        ]
        [
          (viz.panel {
            title = "Excused downtime";
            type = "stat";
            w = 6;
            h = 6;
            description = "Total excused downtime across endpoints in the rolling seven-day window.";
            targets = [
              {
                expr = "sum(endpoint:excused_seconds_7d) or vector(0)";
                instant = true;
              }
            ];
            unit = "dtdurations";
            options = {
              colorMode = "none";
              graphMode = "none";
            };
          })
        ]
        [
          (viz.panel {
            title = "Error budget remaining";
            type = "bargauge";
            w = 12;
            h = 12;
            description = "1.0 means the budget is untouched; 0 means it is spent; negative means the ${toString sloTargetPercent}% objective is already breached.";
            targets = [
              {
                expr = "min by (endpoint) (endpoint:error_budget_remaining_7d)";
                legend = "{{endpoint}}";
                instant = true;
              }
            ];
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 1;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.25;
              }
              {
                color = "green";
                value = 0.5;
              }
            ];
            options.displayMode = "gradient";
          })
          (viz.panel {
            title = "Availability against target";
            type = "bargauge";
            w = 12;
            h = 12;
            targets = [
              {
                expr = "min by (endpoint) (endpoint:availability_7d)";
                legend = "{{endpoint}}";
                instant = true;
              }
            ];
            unit = viz.units.percentunit;
            # Anchoring the bar at the target rather than at zero is what
            # makes a 99.2% and a 99.9% endpoint visibly different.
            min = observability.slo.availability;
            max = 1;
            decimals = 3;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = observability.slo.availability;
              }
              {
                color = "green";
                value = 0.999;
              }
            ];
            options.displayMode = "lcd";
          })
        ]
        [ (viz.row "Trends") ]
        [
          (viz.panel {
            title = "Error budget burn-down";
            w = 12;
            h = 8;
            expr = "min by (endpoint) (endpoint:error_budget_remaining_7d)";
            legend = "{{endpoint}}";
            unit = viz.units.percentunit;
            max = 1;
            custom = {
              fillOpacity = 0;
              thresholdsStyle.mode = "dashed";
            };
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 0;
              }
            ];
            color.mode = "palette-classic";
            options.legend.placement = "right";
          })
          (viz.panel {
            title = "p95 latency";
            w = 12;
            h = 8;
            description = "Each endpoint against its own objective. The dashed threshold band is only the class default; the `objective` series is the number the alert actually compares against.";
            # The threshold below is one flat line, and since the objective is
            # now per application it is no longer the line every endpoint is
            # held to. Draw the real objectives from the same series the alert
            # joins on, so a reader can see which endpoint has room and which
            # is close.
            targets = [
              {
                expr = "max by (endpoint) (endpoint:latency_p95_7d)";
                legend = "{{endpoint}}";
              }
              {
                expr = "max by (endpoint) (endpoint:latency_objective_seconds)";
                legend = "{{endpoint}} objective";
              }
            ];
            unit = viz.units.seconds;
            min = 0;
            custom = {
              fillOpacity = 0;
              thresholdsStyle.mode = "dashed";
            };
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = observability.slo.latencySeconds.internal;
              }
            ];
            color.mode = "palette-classic";
            options.legend.placement = "right";
          })
        ]
      ];
    };

    "log-explorer.json" = viz.dashboard {
      uid = "log-explorer";
      title = "System log explorer";
      tags = [
        "provisioned"
        "logs"
      ];
      description = "Journal from the selected host. User journals are dropped and secrets redacted before they reach Loki.";
      from = "now-1h";
      templating.list = [
        {
          name = "host";
          label = "Host";
          type = "query";
          datasource.uid = "loki";
          query = {
            refId = "LokiVariableQueryEditor-VariableQuery";
            type = 1;
            label = "host";
            stream = "{}";
          };
          # Keep the current single-host workflow intact until remote journals
          # arrive; the selector discovers those hosts from Loki automatically.
          includeAll = false;
          multi = false;
          refresh = 2;
          sort = 1;
          current = {
            selected = true;
            text = "link";
            value = "link";
          };
        }
        {
          name = "unit";
          label = "Unit";
          type = "query";
          datasource.uid = "loki";
          query = {
            refId = "LokiVariableQueryEditor-VariableQuery";
            type = 1;
            label = "unit";
            stream = ''{host="$host"}'';
          };
          includeAll = true;
          multi = true;
          # Loki labels are time-bounded, so the variable refreshes with
          # the range rather than only on dashboard load.
          allValue = ".+";
          refresh = 2;
          sort = 1;
        }
        {
          # Driven off the label rather than a hand-written list: Alloy's
          # journal priority keyword resolves to `error`/`info`/`notice` here,
          # not the classic syslog `err`/`warning` spellings, so a fixed list
          # offers values that match nothing.
          name = "level";
          label = "Level";
          type = "query";
          datasource.uid = "loki";
          query = {
            refId = "LokiVariableQueryEditor-VariableQuery";
            type = 1;
            label = "level";
            stream = ''{host="$host"}'';
          };
          includeAll = true;
          multi = true;
          allValue = ".+";
          refresh = 2;
          sort = 1;
        }
        {
          name = "search";
          label = "Search";
          type = "textbox";
          query = "";
          current = {
            text = "";
            value = "";
          };
        }
      ];
      rows = [
        [
          (viz.panel {
            title = "Log volume by level";
            w = 24;
            h = 6;
            datasource = "loki";
            # `count_over_time` with $__auto makes one bar per plotted
            # bucket, which is what Explore's own volume histogram does.
            expr = ''sum by (level) (count_over_time({host="$host", unit=~"$unit", level=~"$level"} |= `$search` [$__auto]))'';
            legend = "{{level}}";
            unit = viz.units.short;
            decimals = 0;
            custom = viz.barsCustom;
            overrides = viz.logLevelOverrides;
            options.legend = {
              calcs = [ "sum" ];
              displayMode = "list";
              placement = "bottom";
              showLegend = true;
            };
          })
        ]
        [
          (viz.panel {
            title = "Journal";
            type = "logs";
            w = 24;
            h = 22;
            datasource = "loki";
            expr = ''{host="$host", unit=~"$unit", level=~"$level"} |= `$search`'';
          })
        ]
        [ (viz.row "Noisiest units") ]
        [
          (viz.panel {
            title = "Lines by unit";
            type = "bargauge";
            w = 12;
            h = 9;
            datasource = "loki";
            targets = [
              {
                expr = ''topk(15, sum by (unit) (count_over_time({host="$host", unit=~"$unit"} [$__range])))'';
                legend = "{{unit}}";
                instant = true;
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            color.mode = "continuous-BlPu";
          })
          (viz.panel {
            title = "Warnings and errors by unit";
            type = "bargauge";
            w = 12;
            h = 9;
            datasource = "loki";
            targets = [
              {
                expr = ''topk(15, sum by (unit) (count_over_time({host="$host", level=~"emerg|alert|crit|critical|err|error|warn|warning"} [$__range])))'';
                legend = "{{unit}}";
                instant = true;
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            color.mode = "continuous-YlRd";
          })
        ]
      ];
    };

    "dns.json" = viz.dashboard {
      uid = "dns";
      title = "DNS / Blocky";
      tags = [
        "provisioned"
        "dns"
      ];
      description = "Blocky across every internal resolver: volume, what is blocked and by which rule, cache and prefetch behaviour, and the upstream latency that is the only part of the path that is actually slow. Prometheus panels honour the resolver picker; the Loki panels are link-only, because impa's journal is not shipped.";
      # Nothing here updates faster than the 60s scrape.
      refresh = "1m";
      templating.list = [
        {
          name = "resolver";
          label = "Resolver";
          type = "query";
          datasource.uid = "prometheus";
          # Scoped to the registry's resolver hosts on purpose: a bare
          # `label_values(resolver)` also surfaces long-dead instances on any
          # window wider than the scrape retention.
          query = ''label_values(blocky_query_total{instance=~"${resolverHostRegex}"}, resolver)'';
          definition = ''label_values(blocky_query_total{instance=~"${resolverHostRegex}"}, resolver)'';
          multi = true;
          includeAll = true;
          allValue = ".*";
          current = {
            text = "All";
            value = "$__all";
          };
        }
      ];
      rows = [
        [ (viz.row "Service level") ]
        [
          (viz.panel {
            title = "Blocking";
            type = "stat";
            w = 4;
            h = 5;
            # `min by` so either resolver disabling filtering turns this red.
            expr = ''min by (resolver) (blocky_blocking_enabled{instance=~"${resolverHostRegex}",resolver=~"$resolver"})'';
            legend = "{{resolver}}";
            mappings = viz.boolMapping {
              falseText = "DISABLED";
              trueText = "ENABLED";
              falseColor = "red";
              trueColor = "green";
            };
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Query rate";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''sum(rate(blocky_query_total{resolver=~"$resolver"}[$__rate_interval]))'';
            unit = viz.units.reqps;
            decimals = 1;
            thresholds = [ { color = "blue"; } ];
            options = {
              graphMode = "area";
              showPercentChange = true;
            };
          })
          (viz.panel {
            title = "Blocked";
            type = "stat";
            w = 4;
            h = 5;
            # Numerator and denominator must be the same counter. Dividing
            # `blocky_response_total` by `blocky_query_total` compares two
            # different populations: the response counter is only incremented
            # when resolution succeeded, so it omits errors entirely.
            expr = ''sum(rate(blocky_response_total{response_type="BLOCKED",resolver=~"$resolver"}[$__rate_interval])) / sum(rate(blocky_response_total{resolver=~"$resolver"}[$__rate_interval]))'';
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 1;
            thresholds = [ { color = "purple"; } ];
            options.graphMode = "area";
          })
          (viz.panel {
            title = "Cache hit rate";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''sum(rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) / (sum(rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) + sum(rate(blocky_cache_misses_total{resolver=~"$resolver"}[$__rate_interval])))'';
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 1;
            # Steady state here is ~0.93, so the old 0.3/0.6 steps could never
            # fire. These are set where a real regression would show.
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.6;
              }
              {
                color = "green";
                value = 0.85;
              }
            ];
            options.graphMode = "area";
          })
          (viz.panel {
            title = "Blocky upstream response p95";
            type = "stat";
            w = 4;
            h = 5;
            description = "95th percentile for queries that leave Blocky. Its configured upstream can be local Unbound or a cache response, so this is not general Internet DNS latency. The all-traffic p95 is ~5ms no matter how bad this gets, because ~97% of requests are answered from cache or a blocklist.";
            expr = ''histogram_quantile(0.95, sum by (le) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])))'';
            unit = viz.units.seconds;
            decimals = 2;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.3;
              }
              {
                color = "red";
                value = 1.0;
              }
            ];
            options = {
              graphMode = "area";
              showPercentChange = true;
              # Slower is worse, so a rising delta must read red.
              percentChangeColorMode = "inverted";
            };
          })
          (viz.panel {
            title = "Upstream failures";
            type = "stat";
            w = 4;
            h = 5;
            description = "Resolution failures in the visible window. Never plot the raw counter: it accumulates across restarts and a single upstream stall pushes it into the tens of thousands, after which it reads catastrophic forever.";
            expr = ''sum(increase(blocky_error_total{resolver=~"$resolver"}[$__range])) or vector(0)'';
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 1;
              }
              {
                color = "red";
                value = 100;
              }
            ];
            options = {
              graphMode = "none";
              colorMode = "background";
            };
          })
        ]
        [ (viz.row "Resolver health") ]
        [
          (viz.panel {
            title = "Resolver reachability";
            type = "state-timeline";
            w = 10;
            h = 6;
            description = "Deliberately not scoped to the resolver picker: you want to see a resolver disappear even when it is filtered out of every other panel.";
            expr = ''up{job="blocky"}'';
            legend = "{{resolver}}";
            mappings = viz.boolMapping {
              falseText = "UNREACHABLE";
              trueText = "UP";
            };
            options = {
              mergeValues = true;
              showValue = "never";
              legend.showLegend = true;
            };
          })
          (viz.panel {
            title = "Resolver comparison";
            type = "table";
            w = 14;
            h = 6;
            description = "Six metrics against every resolver. `List age` is each host's own 4h refresh timer, so the two numbers differ normally; one climbing past a few hours on its own is a stale blocklist.";
            targets = [
              {
                expr = ''sum by (resolver) (rate(blocky_query_total{resolver=~"$resolver"}[$__rate_interval]))'';
                instant = true;
                format = "table";
              }
              {
                # The zero-fill is required: a resolver that has blocked
                # nothing selects an empty set and would drop out of the
                # table entirely rather than showing 0%.
                expr = ''(sum by (resolver) (increase(blocky_response_total{response_type="BLOCKED",resolver=~"$resolver"}[$__range])) or (sum by (resolver) (increase(blocky_response_total{resolver=~"$resolver"}[$__range])) * 0)) / sum by (resolver) (increase(blocky_response_total{resolver=~"$resolver"}[$__range]))'';
                instant = true;
                format = "table";
              }
              {
                expr = ''sum by (resolver) (rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) / (sum by (resolver) (rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) + sum by (resolver) (rate(blocky_cache_misses_total{resolver=~"$resolver"}[$__rate_interval])))'';
                instant = true;
                format = "table";
              }
              {
                expr = ''histogram_quantile(0.95, sum by (le, resolver) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])))'';
                instant = true;
                format = "table";
              }
              {
                expr = ''max by (resolver) (time() - blocky_last_list_group_refresh_timestamp_seconds{instance=~"${resolverHostRegex}",resolver=~"$resolver"})'';
                instant = true;
                format = "table";
              }
              {
                expr = ''sum by (resolver) (increase(blocky_error_total{resolver=~"$resolver"}[$__range]))'';
                instant = true;
                format = "table";
              }
            ];
            transformations = viz.joinedInstantTable {
              keyField = "resolver";
              keyLabel = "Resolver";
              columns = [
                "Queries/s"
                "Blocked"
                "Cache hit"
                "Upstream p95"
                "List age"
                "Errors"
              ];
            };
            unit = viz.units.short;
            decimals = 2;
            options = {
              cellHeight = "sm";
              showHeader = true;
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Queries/s";
                  desc = true;
                }
              ];
            };
            # Matchers use the renamed columns: overrides run after
            # transformations.
            overrides = [
              (viz.overrideByName "Resolver" [ viz.pillCell ])
              (viz.overrideByName "Queries/s" [
                {
                  id = "unit";
                  value = viz.units.reqps;
                }
              ])
              (viz.overrideByName "Blocked" [
                {
                  id = "unit";
                  value = viz.units.percentunit;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 1;
                }
                (viz.gaugeCell { mode = "gradient"; })
              ])
              (viz.overrideByName "Cache hit" [
                {
                  id = "unit";
                  value = viz.units.percentunit;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 1;
                }
                (viz.gaugeCell { mode = "gradient"; })
              ])
              (viz.overrideByName "Upstream p95" [
                {
                  id = "unit";
                  value = viz.units.seconds;
                }
              ])
              (viz.overrideByName "List age" [
                {
                  id = "unit";
                  value = viz.units.duration;
                }
              ])
              (viz.overrideByName "Errors" [
                {
                  id = "unit";
                  value = viz.units.none;
                }
                {
                  id = "decimals";
                  value = 0;
                }
                (viz.colorBackgroundCell { mode = "basic"; })
                {
                  id = "thresholds";
                  value = {
                    mode = "absolute";
                    steps = viz.thresholdSteps [
                      { color = "green"; }
                      {
                        color = "red";
                        value = 1;
                      }
                    ];
                  };
                }
              ])
            ];
          })
        ]
        [ (viz.row "Chain health") ]
        [
          (viz.panel {
            title = "Diagnostic DNS assertions";
            type = "state-timeline";
            w = 16;
            h = 7;
            description = "UDP and TCP checks for a public positive record. They diagnose this resolver chain only; they are not general Internet DNS health. Compare with probe reachability to distinguish a failed assertion from missing telemetry.";
            expr = ''probe_success{job="blackbox-dns-checks",resolver=~"$resolver"}'';
            legend = "{{resolver}} · {{layer}} · {{vantage}} · {{transport}}";
            mappings = viz.boolMapping {
              falseText = "ASSERTION FAILED";
              trueText = "PASSED";
            };
            options = {
              mergeValues = true;
              showValue = "never";
            };
          })
          (viz.panel {
            title = "Diagnostic probe reachability";
            type = "state-timeline";
            w = 8;
            h = 7;
            description = "Blackbox scrape reachability for each diagnostic check. It is separate from assertion success; gaps are missing telemetry, never healthy results.";
            expr = ''up{job="blackbox-dns-checks",resolver=~"$resolver"}'';
            legend = "{{resolver}} · {{layer}} · {{vantage}} · {{transport}}";
            mappings = viz.boolMapping {
              falseText = "PROBE UNREACHABLE";
              trueText = "REACHABLE";
            };
            options = {
              mergeValues = true;
              showValue = "never";
            };
          })
        ]
        [ (viz.row "Resolver telemetry") ]
        [
          (viz.panel {
            title = "Resolver exporter reachability";
            type = "state-timeline";
            w = 8;
            h = 6;
            description = "Prometheus scrape reachability for the three resolver layers. A gap is missing telemetry, not a healthy zero.";
            expr = ''up{job=~"blocky|dnscrypt-proxy|unbound",resolver=~"$resolver"}'';
            legend = "{{resolver}} {{job}}";
            mappings = viz.boolMapping {
              falseText = "UNREACHABLE";
              trueText = "UP";
            };
            options = {
              mergeValues = true;
              showValue = "never";
            };
          })
          (viz.panel {
            title = "Unbound statistics collection";
            type = "state-timeline";
            w = 8;
            h = 6;
            description = "The exporter was scraped, then separately reports whether it could collect Unbound control-socket statistics. A gap is missing telemetry.";
            expr = ''unbound_up{job="unbound",resolver=~"$resolver"}'';
            legend = "{{resolver}}";
            mappings = viz.boolMapping {
              falseText = "COLLECTION FAILED";
              trueText = "COLLECTING";
            };
            options = {
              mergeValues = true;
              showValue = "never";
            };
          })
          (viz.panel {
            title = "Resolver systemd units";
            type = "state-timeline";
            w = 8;
            h = 6;
            description = "Node Exporter's systemd collector reports unit active state. This is process state, not a DNS assertion; a dnscrypt-proxy restart is not incident duration. A gap is missing telemetry.";
            expr = ''node_systemd_unit_state{job=~"(${resolverHostRegex})-node",instance=~"${resolverHostRegex}",name=~"blocky.service|dnscrypt-proxy.service|unbound.service",state="active"}'';
            legend = "{{instance}} {{name}}";
            mappings = viz.boolMapping {
              falseText = "INACTIVE";
              trueText = "ACTIVE";
            };
            options = {
              mergeValues = true;
              showValue = "never";
            };
          })
        ]
        [ (viz.row "Inner-layer workload") ]
        [
          (viz.panel {
            title = "DNSCrypt workload";
            w = 12;
            h = 7;
            description = "Queries handled by dnscrypt-proxy itself, not Blocky's client/filtering traffic. The pinned generator's counter is shown as a 60s-scrape-safe rate.";
            expr = ''sum by (resolver) (rate(dnscrypt_proxy_queries_total{job="dnscrypt-proxy",resolver=~"$resolver"}[$__rate_interval]))'';
            legend = "{{resolver}} queries";
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom.fillOpacity = 15;
          })
          (viz.panel {
            title = "Unbound workload";
            w = 12;
            h = 7;
            description = "Queries handled by Unbound. Thread labels are aggregated so the resolver comparison stays readable.";
            expr = ''sum by (resolver) (rate(unbound_queries_total{job="unbound",resolver=~"$resolver"}[$__rate_interval]))'';
            legend = "{{resolver}} queries";
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom.fillOpacity = 15;
          })
        ]
        [ (viz.row "Inner-layer cache behavior") ]
        [
          (viz.panel {
            title = "DNSCrypt cache activity";
            w = 12;
            h = 7;
            description = "dnscrypt-proxy cache hits and misses. This cache is separate from Blocky's cache and from Unbound's cache.";
            targets = [
              {
                expr = ''sum by (resolver) (rate(dnscrypt_proxy_cache_hits_total{job="dnscrypt-proxy",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "{{resolver}} hits";
              }
              {
                expr = ''sum by (resolver) (rate(dnscrypt_proxy_cache_misses_total{job="dnscrypt-proxy",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "{{resolver}} misses";
              }
            ];
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom.fillOpacity = 15;
          })
          (viz.panel {
            title = "Unbound cache and prefetch";
            w = 12;
            h = 7;
            description = "Unbound cache hits, misses, and prefetches. Thread labels are aggregated so the resolver comparison stays readable.";
            targets = [
              {
                expr = ''sum by (resolver) (rate(unbound_cache_hits_total{job="unbound",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "{{resolver}} hits";
              }
              {
                expr = ''sum by (resolver) (rate(unbound_cache_misses_total{job="unbound",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "{{resolver}} misses";
              }
              {
                expr = ''sum by (resolver) (rate(unbound_prefetches_total{job="unbound",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "{{resolver}} prefetches";
              }
            ];
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom.fillOpacity = 15;
          })
        ]
        [ (viz.row "Resolver pressure") ]
        [
          (viz.panel {
            title = "Unbound request-list pressure";
            w = 24;
            h = 7;
            description = "Current Unbound request-list occupancy. Thread labels are aggregated to the worst thread per resolver; this is a gauge, not an alert threshold.";
            targets = [
              {
                expr = ''max by (resolver) (unbound_request_list_current_all{job="unbound",resolver=~"$resolver"})'';
                legend = "{{resolver}} all";
              }
              {
                expr = ''max by (resolver) (unbound_request_list_current_user{job="unbound",resolver=~"$resolver"})'';
                legend = "{{resolver}} user";
              }
              {
                expr = ''max by (resolver) (unbound_request_list_current_replies{job="unbound",resolver=~"$resolver"})'';
                legend = "{{resolver}} replies";
              }
            ];
            unit = viz.units.short;
            min = 0;
            decimals = 0;
            custom.fillOpacity = 10;
          })
        ]
        [ (viz.row "Inner-layer latency") ]
        [
          (viz.panel {
            title = "DNSCrypt server response time";
            w = 12;
            h = 7;
            description = "Average per-server response time reported by the pinned dnscrypt-proxy generator. It is service-reported server timing, not a whole-path WAN latency SLI.";
            expr = ''dnscrypt_proxy_server_response_time_average_ms{job="dnscrypt-proxy",resolver=~"$resolver"}'';
            legend = "{{resolver}} {{server}}";
            unit = viz.units.milliseconds;
            min = 0;
            decimals = 2;
            custom.fillOpacity = 10;
          })
          (viz.panel {
            title = "Unbound recursive timing";
            w = 12;
            h = 7;
            description = "Average time for Unbound queries needing recursive processing; cached requests are excluded by the exporter metric definition.";
            expr = ''unbound_recursion_time_seconds_avg{job="unbound",resolver=~"$resolver"}'';
            legend = "{{resolver}} average";
            unit = viz.units.seconds;
            min = 0;
            decimals = 3;
            custom.fillOpacity = 10;
          })
        ]
        [ (viz.row "Traffic") ]
        [
          (viz.panel {
            title = "Answers by outcome";
            w = 16;
            h = 8;
            description = "Counted from the latency histogram, not from blocky_response_total: the histogram is observed unconditionally, while the response counter is only incremented when resolution succeeded. The response counter therefore has no `err` series at all and structurally cannot show failures.";
            expr = ''sum by (response_type) (rate(blocky_request_duration_seconds_count{resolver=~"$resolver"}[$__rate_interval]))'';
            legend = "{{response_type}}";
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom = {
              fillOpacity = 50;
              stacking = {
                mode = "normal";
                group = "A";
              };
              # Draw a visible gap when a 60s scrape is missed instead of a
              # straight line through the hole.
              insertNulls = 90000;
            };
            options.tooltip.hideZeros = true;
            overrides = [
              (viz.overrideByRegexp "/(?i)err/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "red";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)blocked/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "orange";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)cached/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "green";
                  };
                }
              ])
              (viz.overrideByRegexp "/(?i)resolved/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "blue";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Record types";
            type = "barchart";
            w = 8;
            h = 8;
            description = "A dozen record types is well past the point a pie chart stays readable. The aggregate query estimates display as whole counts.";
            targets = [
              {
                expr = ''sum by (type) (increase(blocky_query_total{resolver=~"$resolver"}[$__range]))'';
                instant = true;
                format = "table";
              }
            ];
            # Mandatory: a barchart needs a string x-field and refuses the
            # Time column that `format = "table"` brings along.
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName.Time = true;
                  indexByName = { };
                  renameByName.Value = "Queries";
                };
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            color.mode = "continuous-BlPu";
            options = {
              xField = "type";
              orientation = "horizontal";
              showValue = "auto";
              legend.showLegend = false;
            };
          })
        ]
        [ (viz.row "Clients") ]
        [
          (viz.panel {
            title = "Query rate by client";
            w = 12;
            h = 8;
            description = "clientLookup.clients in the blocky config now names every registry host, so current data carries real hostnames. The label_replace stays for the retention window: series older than that deploy still carry the comma-joined reverse-DNS labels blocky used to mint fresh on every restart. It rewrites only comma-bearing labels, and runs on the raw series -- which still carry distinct type labels -- so the outer sum merges them without colliding.";
            expr = ''sum by (client) (label_replace(rate(blocky_query_total{resolver=~"$resolver"}[$__rate_interval]), "client", "internal services", "client", ".*,.*"))'';
            legend = "{{client}}";
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom = {
              fillOpacity = 30;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            options = {
              # Bottom, like every other timeseries here. A right-placed
              # legend on a half-width panel spends more of the panel on
              # names than on the plot, which is what made the old version of
              # this panel render as a sliver.
              legend.calcs = [
                "mean"
                "max"
              ];
              tooltip.hideZeros = true;
            };
          })
          (viz.panel {
            title = "Client detail";
            type = "table";
            w = 12;
            h = 8;
            datasource = "loki";
            description = "From blocky's query log via Loki, so `client_ip` is the real source address with none of the comma-joined PTR mess the Prometheus client label carries. Per-client blocked counts do not exist in Prometheus at all. link only: impa's journal is not shipped.";
            targets = [
              {
                expr = ''sum by (client_ip) (count_over_time({unit="blocky.service"} | logfmt | client_ip != "" [$__range]))'';
                instant = true;
                queryType = "instant";
                format = "table";
              }
              {
                expr = ''sum by (client_ip) (count_over_time({unit="blocky.service"} |= "response_type=BLOCKED" | logfmt | client_ip != "" [$__range]))'';
                instant = true;
                queryType = "instant";
                format = "table";
              }
              {
                expr = ''sum by (client_ip) (count_over_time({unit="blocky.service"} |= "response_type=BLOCKED" | logfmt | client_ip != "" [$__range])) / sum by (client_ip) (count_over_time({unit="blocky.service"} | logfmt | client_ip != "" [$__range]))'';
                instant = true;
                queryType = "instant";
                format = "table";
              }
            ];
            transformations = viz.joinedInstantTable {
              keyField = "client_ip";
              keyLabel = "Client";
              columns = [
                "Queries"
                "Blocked"
                "Blocked share"
              ];
            };
            unit = viz.units.short;
            decimals = 0;
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Queries";
                  desc = true;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Client" [ viz.pillCell ])
              (viz.overrideByName "Blocked share" [
                {
                  id = "unit";
                  value = viz.units.percentunit;
                }
                {
                  id = "min";
                  value = 0;
                }
                {
                  id = "max";
                  value = 1;
                }
                {
                  id = "decimals";
                  value = 1;
                }
                (viz.gaugeCell { mode = "gradient"; })
              ])
              (viz.overrideByName "Queries" [
                {
                  id = "custom.footer";
                  value.reducers = [ "sum" ];
                }
              ])
              (viz.overrideByName "Blocked" [
                {
                  id = "custom.footer";
                  value.reducers = [ "sum" ];
                }
              ])
            ];
          })
        ]
        [ (viz.row "What is being blocked") ]
        [
          (viz.panel {
            title = "Top blocked domains";
            type = "table";
            w = 7;
            h = 9;
            datasource = "loki";
            description = "Prometheus has no domain label anywhere -- by design, for cardinality -- so this is only derivable from the query log. Must stay an instant query: grouping by question_name over a range trips Loki's 500-series limit.";
            targets = [
              {
                expr = ''topk(15, sum by (question_name) (count_over_time({unit="blocky.service"} |= "response_type=BLOCKED" | logfmt | question_name != "" [$__range])))'';
                instant = true;
                queryType = "instant";
                format = "table";
              }
            ];
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName.Time = true;
                  indexByName = { };
                  renameByName = {
                    question_name = "Domain";
                    Value = "Blocked";
                  };
                };
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Blocked";
                  desc = true;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Blocked" [
                (viz.gaugeCell { mode = "gradient"; })
                {
                  id = "custom.width";
                  value = 160;
                }
              ])
            ];
          })
          (viz.panel {
            title = "Top matched blocklist rules";
            type = "table";
            w = 7;
            h = 9;
            datasource = "loki";
            description = "Answers 'which of my blocklists is actually doing anything'. The regexp parser is required: logfmt truncates response_reason at the first space and yields a bare BLOCKED for every line, losing the matched wildcard. The optional middle branch keeps the BLOCKED CNAME and BLOCKED IP variants, which a bare 'BLOCKED \\(' would drop; it matches the sibling 'Blocked by denylist group' panel.";
            targets = [
              {
                expr = ''topk(15, sum by (rule) (count_over_time({unit="blocky.service"} |= "response_type=BLOCKED" | regexp "response_reason=BLOCKED(?: [A-Z]+)? \\((?P<rule>[^)]*)\\)" | rule != "" [$__range])))'';
                instant = true;
                queryType = "instant";
                format = "table";
              }
            ];
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName.Time = true;
                  indexByName = { };
                  renameByName = {
                    rule = "Rule";
                    Value = "Hits";
                  };
                };
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Hits";
                  desc = true;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Hits" [
                (viz.gaugeCell { mode = "gradient"; })
                {
                  id = "custom.width";
                  value = 160;
                }
              ])
            ];
          })
          (viz.panel {
            title = "Blocked by denylist group";
            type = "bargauge";
            w = 4;
            h = 9;
            description = "The raw reason label mixes which list matched with how it matched (BLOCKED / BLOCKED CNAME / BLOCKED IP). The optional middle branch folds all three into the group name.";
            targets = [
              {
                # The capture must be non-empty: label_replace deletes the
                # label outright when the capture is empty, which is what
                # collapses the naive form into one unlabelled series.
                expr = ''sum by (list_group) (label_replace(increase(blocky_response_total{response_type="BLOCKED",resolver=~"$resolver"}[$__range]), "list_group", "$1", "reason", "BLOCKED(?: [A-Z]+)? \\((.*)\\)"))'';
                legend = "{{list_group}}";
                instant = true;
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            color.mode = "continuous-YlRd";
            options.namePlacement = "top";
          })
          (viz.panel {
            title = "Denylist size by group";
            # A bargauge is wrong here: the groups span two orders of
            # magnitude -- security is in the hundreds of thousands next to
            # fakenews in the low thousands -- and Grafana has no log scale
            # for it, so the small groups render as unreadable slivers.
            # Per-series max overrides would fix the fill and destroy
            # cross-group comparability. Splitting by resolver rather than
            # taking `max` also keeps it honest when the two stop agreeing,
            # which is exactly when a failed download matters.
            type = "table";
            w = 6;
            h = 9;
            description = "Entries per denylist group, per resolver. Near-static: it moves only when a list refreshes, so a group collapsing toward zero means a failed download.";
            targets = [
              {
                expr = ''sum by (resolver, group) (blocky_denylist_cache_entries{instance=~"${resolverHostRegex}",resolver=~"$resolver"})'';
                instant = true;
                format = "table";
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            transformations = [
              {
                id = "organize";
                options = {
                  excludeByName.Time = true;
                  indexByName = {
                    resolver = 0;
                    group = 1;
                    Value = 2;
                  };
                  renameByName = {
                    resolver = "Resolver";
                    group = "Group";
                    Value = "Entries";
                  };
                };
              }
              {
                id = "sortBy";
                options = {
                  fields = { };
                  sort = [
                    {
                      field = "Entries";
                      desc = true;
                    }
                  ];
                };
              }
            ];
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
            };
            overrides = [
              (viz.overrideByName "Resolver" [ viz.pillCell ])
              (viz.overrideByName "Group" [ viz.pillCell ])
            ];
          })
        ]
        [ (viz.row "Latency") ]
        [
          (viz.panel (
            {
              title = "Upstream latency distribution";
              type = "heatmap";
              w = 12;
              h = 9;
              description = "Only response_type=RESOLVED. Roughly 97% of all requests are answered from cache or a blocklist and land in the first 5ms bucket, so an unscoped heatmap is a single solid band.";
            }
            // viz.heatmapBuckets {
              expr = ''sum by (le) (increase(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval]))'';
              unit = viz.units.seconds;
              scheme = "Turbo";
            }
          ))
          (viz.panel {
            title = "Upstream percentiles";
            w = 12;
            h = 9;
            description = "No p99: the histogram's top bucket is le=2.0, so p99 and above are pinned to the bucket edge and draw a flat line that carries no information. The mean is the only one of these four that is not bucket-quantised. See 'Slower than 2s' for the real tail.";
            targets = [
              {
                expr = ''histogram_quantile(0.50, sum by (le) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])))'';
                legend = "p50";
              }
              {
                expr = ''histogram_quantile(0.90, sum by (le) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])))'';
                legend = "p90";
              }
              {
                expr = ''histogram_quantile(0.95, sum by (le) (rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])))'';
                legend = "p95";
              }
              {
                expr = ''sum(rate(blocky_request_duration_seconds_sum{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])) / sum(rate(blocky_request_duration_seconds_count{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "mean";
              }
            ];
            unit = viz.units.seconds;
            min = 0;
            decimals = 3;
            custom = {
              fillOpacity = 10;
              # Draw the objective lines on the chart rather than only
              # tinting a number somewhere else.
              thresholdsStyle.mode = "dashed";
            };
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.3;
              }
              {
                color = "red";
                value = 1.0;
              }
            ];
          })
        ]
        [ (viz.row "Latency detail") ]
        [
          (viz.panel {
            title = "p95 by outcome";
            w = 10;
            h = 7;
            description = "The log-10 y-axis is mandatory: cached, blocked, custom-DNS and special-use answers all sit near 5ms while upstream resolution sits near 1s, and a linear axis flattens five of the six series onto the baseline. Aggregating by (le, response_type) is safe here because this is a timeseries; the multi-frame trap is heatmap-specific.";
            expr = ''histogram_quantile(0.95, sum by (le, response_type) (rate(blocky_request_duration_seconds_bucket{resolver=~"$resolver"}[$__rate_interval])))'';
            legend = "{{response_type}}";
            unit = viz.units.seconds;
            min = 0;
            decimals = 3;
            custom = {
              fillOpacity = 0;
              scaleDistribution = {
                type = "log";
                log = 10;
              };
            };
            options.tooltip.hideZeros = true;
          })
          (viz.panel {
            title = "Slower than 2s";
            type = "stat";
            w = 4;
            h = 7;
            description = "Resolutions past the histogram's top bucket. These are invisible to every quantile on this dashboard, so a count of what fell off the end is the only truthful statement about the tail. The le=\"2.0\" string is exact: le=\"2\" selects nothing.";
            expr = ''sum(rate(blocky_request_duration_seconds_count{response_type="RESOLVED",resolver=~"$resolver"}[$__rate_interval])) - sum(rate(blocky_request_duration_seconds_bucket{response_type="RESOLVED",le="2.0",resolver=~"$resolver"}[$__rate_interval]))'';
            unit = viz.units.reqps;
            min = 0;
            decimals = 3;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.001;
              }
              {
                color = "red";
                value = 0.01;
              }
            ];
            options = {
              graphMode = "area";
              colorMode = "value";
            };
          })
          (viz.panel {
            title = "External view (blackbox probe)";
            w = 10;
            h = 7;
            description = "An off-box check of the generated private record through Blocky, not general Internet DNS health. phase=request is the real wire time; probe_dns_lookup_time_seconds is NOT DNS latency -- it is the resolve phase for a literal IP and reads microseconds of noise. probe_dns_query_succeeded rather than probe_success, because probe_success also folds in an answer-RR regex assertion that can read 0 while every query is being answered correctly.";
            targets = [
              {
                expr = ''probe_dns_duration_seconds{job="blackbox-dns",phase="request",resolver=~"$resolver"}'';
                legend = "{{resolver}} request";
              }
              {
                expr = ''min by (resolver) (probe_dns_query_succeeded{job="blackbox-dns",resolver=~"$resolver"})'';
                legend = "{{resolver}} answered";
              }
            ];
            unit = viz.units.seconds;
            min = 0;
            decimals = 4;
            overrides = [
              (viz.overrideByRegexp "/answered$/" [
                {
                  id = "unit";
                  value = viz.units.none;
                }
                {
                  id = "max";
                  value = 1;
                }
                {
                  id = "custom.axisPlacement";
                  value = "right";
                }
                {
                  id = "custom.lineInterpolation";
                  value = "stepAfter";
                }
              ])
            ];
          })
        ]
        [ (viz.row "Cache and prefetch") ]
        [
          (viz.panel {
            title = "Cache hit ratio";
            w = 8;
            h = 7;
            description = "A ratio that sits at ~93% and drops to ~70% after a restart is a shape, not a number; the stat tile at the top of this dashboard cannot show the recovery curve.";
            expr = ''sum(rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) / (sum(rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval])) + sum(rate(blocky_cache_misses_total{resolver=~"$resolver"}[$__rate_interval])))'';
            legend = "Cache hit ratio";
            unit = viz.units.percentunit;
            min = 0;
            max = 1;
            decimals = 2;
            custom = {
              fillOpacity = 20;
              thresholdsStyle.mode = "dashed";
            };
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 0.6;
              }
              {
                color = "green";
                value = 0.85;
              }
            ];
          })
          (viz.panel {
            title = "Cache and prefetch rates";
            w = 8;
            h = 7;
            description = "Misses are mirrored below the axis so the hit/miss balance reads at a glance instead of as four stacked lines.";
            targets = [
              {
                expr = ''sum(rate(blocky_cache_hits_total{resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "Hits";
              }
              {
                expr = ''sum(rate(blocky_cache_misses_total{resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "Misses";
              }
              {
                expr = ''sum(rate(blocky_prefetches_total{resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "Prefetches";
              }
              {
                expr = ''sum(rate(blocky_prefetch_hits_total{resolver=~"$resolver"}[$__rate_interval]))'';
                legend = "Prefetch hits";
              }
            ];
            unit = viz.units.reqps;
            decimals = 2;
            custom.fillOpacity = 20;
            overrides = [ (viz.negativeY "/^Misses$/") ];
          })
          (viz.panel {
            title = "Cache size";
            w = 8;
            h = 7;
            description = "prefetch_domain_name_cache_entries is the number of names blocky is WATCHING to decide whether they qualify for prefetching, not the number it has prefetched. It is normally the larger of the two.";
            targets = [
              {
                expr = ''blocky_cache_entries{instance=~"${resolverHostRegex}",resolver=~"$resolver"}'';
                legend = "{{resolver}} cached answers";
              }
              {
                expr = ''blocky_prefetch_domain_name_cache_entries{instance=~"${resolverHostRegex}",resolver=~"$resolver"}'';
                legend = "{{resolver}} names watched";
              }
            ];
            unit = viz.units.short;
            min = 0;
            decimals = 0;
            custom.fillOpacity = 10;
          })
        ]
        [ (viz.row "Resolver internals") ]
        [
          (viz.panel {
            title = "Prefetch effectiveness";
            type = "stat";
            w = 6;
            h = 5;
            description = "Cache hits served per prefetch issued. clamp_min prevents a divide-by-zero while the prefetcher is idle.";
            expr = ''sum(rate(blocky_prefetch_hits_total{resolver=~"$resolver"}[$__rate_interval])) / clamp_min(sum(rate(blocky_prefetches_total{resolver=~"$resolver"}[$__rate_interval])), 0.0001)'';
            displayName = "hits per prefetch";
            unit = viz.units.short;
            decimals = 1;
            thresholds = [
              { color = "red"; }
              {
                color = "orange";
                value = 2;
              }
              {
                color = "green";
                value = 5;
              }
            ];
            options.graphMode = "area";
          })
          (viz.panel {
            title = "Cache miss to upstream";
            type = "stat";
            w = 6;
            h = 5;
            description = "Share of cache misses that actually cost an upstream trip. Below 1 means prefetch, customDNS or blocking satisfied them without leaving the box; a move toward 100% means prefetching stopped working.";
            expr = ''sum(increase(blocky_response_total{response_type="RESOLVED",resolver=~"$resolver"}[$__range])) / sum(increase(blocky_cache_misses_total{resolver=~"$resolver"}[$__range]))'';
            unit = viz.units.percentunit;
            min = 0;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 0.98;
              }
            ];
            options.graphMode = "none";
          })
          (viz.panel {
            title = "Blocklist freshness";
            type = "stat";
            w = 6;
            h = 5;
            description = "Per resolver, because each host refreshes on its own timer. 5h means one refresh has been missed.";
            expr = ''max by (resolver) (time() - blocky_last_list_group_refresh_timestamp_seconds{instance=~"${resolverHostRegex}",resolver=~"$resolver"})'';
            legend = "{{resolver}}";
            unit = viz.units.duration;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 5 * 3600;
              }
              {
                color = "red";
                value = 26 * 3600;
              }
            ];
            options = {
              graphMode = "none";
              textMode = "value_and_name";
              orientation = "horizontal";
            };
          })
          (viz.panel {
            title = "Blocky process";
            # Three metrics per resolver is a grid, and a `stat` renders a
            # grid as one big labelled number per series -- six of them here,
            # in a quarter of a row. Same reason "Load and host uptime" on the home
            # dashboard is a table.
            type = "table";
            w = 6;
            h = 5;
            description = "Restart detection. Process uptime is time since Blocky started, not DNS availability or incident duration. A Blocky restart can explain an otherwise alarming cache hit rate; a climbing goroutine count is the classic leak signal, and RSS tracks denylist size.";
            targets = [
              {
                expr = ''sum by (resolver) (process_resident_memory_bytes{job="blocky",resolver=~"$resolver"})'';
                instant = true;
                format = "table";
              }
              {
                expr = ''sum by (resolver) (go_goroutines{job="blocky",resolver=~"$resolver"})'';
                instant = true;
                format = "table";
              }
              {
                expr = ''time() - max by (resolver) (process_start_time_seconds{job="blocky",resolver=~"$resolver"})'';
                instant = true;
                format = "table";
              }
            ];
            transformations = viz.joinedInstantTable {
              keyField = "resolver";
              keyLabel = "Resolver";
              columns = [
                "RSS"
                "Goroutines"
                "Process uptime"
              ];
            };
            unit = viz.units.short;
            decimals = 0;
            options = {
              cellHeight = "sm";
              frozenColumns.left = 1;
              sortBy = [
                {
                  displayName = "Process uptime";
                  desc = false;
                }
              ];
            };
            overrides = [
              (viz.overrideByName "Resolver" [ viz.pillCell ])
              (viz.overrideByName "RSS" [
                {
                  id = "unit";
                  value = viz.units.bytes;
                }
              ])
              (viz.overrideByName "Process uptime" [
                {
                  id = "unit";
                  value = viz.units.duration;
                }
              ])
            ];
          })
        ]
        [ (viz.row "Query mix and dead names") ]
        [
          (viz.panel {
            title = "Query type mix";
            w = 12;
            h = 7;
            description = "Drift, not a snapshot. AAAA share tracks IPv6 readiness, HTTPS+SVCB share tracks ECH/HTTP3 adoption, and PTR is largely blocky's own client-name lookups. Percent stacking is the only way a dozen series of wildly different magnitude stay legible together.";
            expr = ''sum by (type) (rate(blocky_query_total{resolver=~"$resolver"}[$__rate_interval]))'';
            legend = "{{type}}";
            unit = viz.units.reqps;
            min = 0;
            decimals = 2;
            custom = {
              fillOpacity = 60;
              lineWidth = 0;
              stacking = {
                mode = "percent";
                group = "A";
              };
            };
            options = {
              tooltip.hideZeros = true;
              legend = {
                displayMode = "table";
                placement = "right";
                calcs = [ "mean" ];
              };
            };
          })
          (viz.panel {
            title = "NXDOMAIN by outcome";
            w = 12;
            h = 7;
            description = "NXDOMAIN arrives from three unrelated places, and lumping them into one rate conflates negative cache hits, special-use domains, blocking side-effects and real upstream NXDOMAIN. With blockType=zeroIp a blocked A/AAAA answers NOERROR with 0.0.0.0, so BLOCKED+NXDOMAIN only appears for record types the zero-IP handler cannot synthesise. The interesting series is RESOLVED: genuine dead names your network keeps asking for.";
            expr = ''sum by (response_type) (rate(blocky_response_total{response_code="NXDOMAIN",resolver=~"$resolver"}[$__rate_interval]))'';
            legend = "{{response_type}}";
            unit = viz.units.reqps;
            min = 0;
            decimals = 3;
            custom = {
              fillOpacity = 30;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            options.tooltip.hideZeros = true;
          })
        ]
        [ (viz.row "Logs (link only)") ]
        [
          (viz.panel {
            title = "Upstream failures";
            type = "logs";
            w = 12;
            h = 9;
            datasource = "loki";
            description = "Pairs with the 'Upstream failures' tile at the top. Do NOT filter on level: Loki classifies every one of blocky's lines as info, including these, because the error text sits inside a multi-line message. Reading 'No logs found' is the correct healthy state.";
            expr = ''{unit="blocky.service"} |~ "ERROR error on processing"'';
            options = {
              sortOrder = "Descending";
              wrapLogMessage = true;
              enableInfiniteScrolling = true;
            };
          })
          (viz.panel {
            title = "Blocklist refresh audit";
            type = "logs";
            w = 12;
            h = 9;
            datasource = "loki";
            description = "Everything blocky says that is not the query-log firehose: per-source list import counts, group totals, startup. Catches a blocklist source that silently started returning a shorter list.";
            expr = ''{unit="blocky.service"} != "queryLog"'';
            options = {
              sortOrder = "Descending";
              wrapLogMessage = true;
              showTime = true;
            };
          })
        ]
      ];
    };

    "telemetry.json" = viz.dashboard {
      uid = "telemetry";
      title = "Telemetry pipeline";
      tags = [
        "provisioned"
        "meta"
      ];
      description = "Prometheus, Loki and Alloy watching themselves. Retention here is ${observability.retention.prometheusTime} or ${observability.retention.prometheusSize}, whichever comes first.";
      rows = [
        [ (viz.row "Prometheus") ]
        [
          (viz.panel {
            title = "Active series";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''prometheus_tsdb_head_series{instance="link"}'';
            legend = "Series";
            unit = viz.units.short;
            thresholds = [ { color = "blue"; } ];
          })
          (viz.panel {
            title = "Block storage";
            type = "stat";
            w = 4;
            h = 5;
            description = "Compared against the 2 GB logical retention limit, which is not a filesystem quota.";
            expr = ''prometheus_tsdb_storage_blocks_bytes{instance="link"}'';
            legend = "Storage";
            unit = viz.units.bytes;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 1800000000;
              }
              {
                color = "red";
                value = 2000000000;
              }
            ];
          })
          (viz.panel {
            title = "Ingestion";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''sum(rate(prometheus_tsdb_head_samples_appended_total{instance="link"}[$__rate_interval]))'';
            legend = "Samples/s";
            unit = viz.units.ops;
            decimals = 0;
            thresholds = [ { color = "blue"; } ];
          })
          (viz.panel {
            title = "Slowest scrape";
            type = "stat";
            w = 4;
            h = 5;
            expr = "max(scrape_duration_seconds)";
            legend = "Duration";
            unit = viz.units.seconds;
            decimals = 3;
            thresholds = [
              { color = "green"; }
              {
                color = "orange";
                value = 1;
              }
              {
                color = "red";
                value = 5;
              }
            ];
          })
          (viz.panel {
            title = "Config reload";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''prometheus_config_last_reload_successful{instance="link"}'';
            legend = "Reload";
            mappings = viz.boolMapping {
              falseText = "FAILED";
              trueText = "OK";
            };
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Rule failures";
            type = "stat";
            w = 4;
            h = 5;
            expr = ''sum(increase(prometheus_rule_evaluation_failures_total{instance="link"}[$__range])) or vector(0)'';
            legend = "Failures";
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
        ]
        [
          (viz.panel {
            title = "Series cardinality by job";
            type = "bargauge";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''topk(15, count by (job) ({__name__=~".+"}))'';
                legend = "{{job}}";
                instant = true;
              }
            ];
            unit = viz.units.short;
            decimals = 0;
            color.mode = "continuous-BlPu";
          })
          (viz.panel {
            title = "Scrape duration by job";
            w = 12;
            h = 8;
            expr = "max by (job) (scrape_duration_seconds)";
            legend = "{{job}}";
            unit = viz.units.seconds;
            min = 0;
            custom.fillOpacity = 0;
            options.legend.placement = "right";
          })
        ]
        [
          (viz.panel {
            title = "Head series and chunks";
            w = 8;
            h = 7;
            targets = [
              {
                expr = ''prometheus_tsdb_head_series{instance="link"}'';
                legend = "Series";
              }
              {
                expr = ''prometheus_tsdb_head_chunks{instance="link"}'';
                legend = "Chunks";
              }
            ];
            unit = viz.units.short;
            min = 0;
          })
          (viz.panel {
            title = "Series churn";
            w = 8;
            h = 7;
            targets = [
              {
                expr = ''sum(rate(prometheus_tsdb_head_series_created_total{instance="link"}[$__rate_interval]))'';
                legend = "Created";
              }
              {
                expr = ''sum(rate(prometheus_tsdb_head_series_removed_total{instance="link"}[$__rate_interval]))'';
                legend = "Removed";
              }
            ];
            unit = viz.units.ops;
          })
          (viz.panel {
            title = "Rule evaluation";
            w = 8;
            h = 7;
            expr = ''max by (rule_group) (prometheus_rule_group_last_duration_seconds{instance="link"})'';
            legend = "{{rule_group}}";
            unit = viz.units.seconds;
            min = 0;
          })
        ]
        [ (viz.row "Loki and Alloy") ]
        [
          (viz.panel {
            title = "Lines shipped";
            type = "stat";
            w = 6;
            h = 5;
            description = "Alloy's own count of entries accepted by Loki. A flat zero here means the write path is broken, not that the box is quiet.";
            expr = ''sum(rate(loki_write_sent_entries_total{instance="link"}[$__rate_interval]))'';
            legend = "Lines/s";
            unit = viz.units.ops;
            decimals = 2;
            thresholds = [
              { color = "red"; }
              {
                color = "green";
                value = 0.001;
              }
            ];
            options.colorMode = "background";
          })
          (viz.panel {
            title = "Entries dropped";
            type = "stat";
            w = 6;
            h = 5;
            expr = ''sum(increase(loki_write_dropped_entries_total{instance="link"}[$__range])) or vector(0)'';
            legend = "Dropped";
            unit = viz.units.none;
            decimals = 0;
            thresholds = [
              { color = "green"; }
              {
                color = "red";
                value = 1;
              }
            ];
            options = {
              colorMode = "background";
              graphMode = "none";
            };
          })
          (viz.panel {
            title = "Ingest volume";
            type = "stat";
            w = 6;
            h = 5;
            expr = ''sum(rate(loki_distributor_bytes_received_total{instance="link"}[$__rate_interval]))'';
            legend = "Bytes/s";
            unit = viz.units.bytesPerSecond;
            thresholds = [ { color = "blue"; } ];
          })
          (viz.panel {
            title = "Active streams";
            type = "stat";
            w = 6;
            h = 5;
            expr = ''sum(loki_ingester_memory_streams{instance="link"}) or vector(0)'';
            legend = "Streams";
            unit = viz.units.short;
            decimals = 0;
            thresholds = [ { color = "blue"; } ];
          })
        ]
        [
          (viz.panel {
            title = "Loki write path";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''sum(rate(loki_write_sent_entries_total{instance="link"}[$__rate_interval]))'';
                legend = "Sent";
              }
              {
                expr = ''sum by (reason) (rate(loki_write_dropped_entries_total{instance="link"}[$__rate_interval]))'';
                legend = "Dropped ({{reason}})";
              }
              {
                expr = ''sum(rate(loki_source_journal_target_lines_total{instance="link"}[$__rate_interval]))'';
                legend = "Journal lines read";
              }
            ];
            unit = viz.units.ops;
            overrides = [
              (viz.overrideByRegexp "/Dropped/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "red";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Loki request latency";
            w = 12;
            h = 8;
            targets = [
              {
                expr = ''histogram_quantile(0.99, sum by (le, route) (rate(loki_request_duration_seconds_bucket{instance="link"}[$__rate_interval])))'';
                legend = "p99 {{route}}";
              }
            ];
            unit = viz.units.seconds;
            min = 0;
            options.legend.placement = "right";
          })
        ]
        [
          (viz.panel {
            title = "Loki responses by status";
            w = 12;
            h = 7;
            expr = ''sum by (status_code) (rate(loki_request_duration_seconds_count{instance="link"}[$__rate_interval]))'';
            legend = "{{status_code}}";
            unit = viz.units.reqps;
            custom = {
              fillOpacity = 40;
              stacking = {
                mode = "normal";
                group = "A";
              };
            };
            overrides = [
              (viz.overrideByRegexp "/^5/" [
                {
                  id = "color";
                  value = {
                    mode = "fixed";
                    fixedColor = "red";
                  };
                }
              ])
            ];
          })
          (viz.panel {
            title = "Exporter self-health";
            w = 12;
            h = 7;
            targets = [
              {
                expr = ''max by (job) (process_resident_memory_bytes{job=~"prometheus|loki|alloy|blackbox|link-node",instance="link"})'';
                legend = "{{job}} RSS";
              }
            ];
            unit = viz.units.bytes;
            min = 0;
            custom.fillOpacity = 10;
          })
        ]
      ];
    };
  };

  dashboards =
    baseDashboards
    // lib.optionalAttrs config.linkCache.enable {
      "nix-cache.json" = import ../../lib/nix-cache-dashboard.nix { inherit lib; };
    };

  expectedCidrs = [
    "192.168.3.0/24"
    "192.168.5.0/24"
    "192.168.6.0/24"
    "10.100.0.0/24"
  ];
in
{
  flake.grafanaDashboards = dashboards;

  perSystem =
    { pkgs, ... }:
    let
      # Keep this small enough for promtool's in-memory test engine while
      # preserving the transition that caused the production failure: the
      # fallback switches from probe_success to up and back inside one range.
      # Both SLIs are subqueries over the same window, so one substitution
      # shrinks both. The window gate expresses the same seven days as an
      # `offset` instead of a range, and it has to shrink by the same factor or
      # a test series would have to carry a week of samples to be eligible.
      shrinkSloWindow =
        builtins.replaceStrings
          [
            "[${observability.slo.window}:1m]"
            "offset ${observability.slo.window}"
          ]
          [
            "[3m:1m]"
            "offset 3m"
          ];
      testExpr = shrinkSloWindow endpointAvailabilityExpr;
      testLatencyExpr = shrinkSloWindow endpointLatencyExpr;
      # The excusal pipeline ranges over already-recorded one-minute samples,
      # not a subquery. Keep that production shape in tests while shrinking
      # the plain seven-day range to three minutes.
      shrinkRecordedSloRange = builtins.replaceStrings [ "[7d]" ] [ "[3m]" ];
      testProbeSuccessUnexcusedExpr = endpointProbeSuccessUnexcused;
      testGoodMinutesExpr = shrinkRecordedSloRange endpointGoodMinutesExpr;
      testCountedMinutesExpr = shrinkRecordedSloRange endpointCountedMinutesExpr;
      testAvailabilityUnexcusedExpr = endpointAvailabilityUnexcusedExpr;
      testRawAvailabilityExpr = testExpr;
      testExcusedSecondsExpr = shrinkRecordedSloRange endpointExcusedSecondsExpr;
      testSloErrorBudgetBreachAndEligibilityExpr = shrinkSloWindow sloErrorBudgetBreachAndEligibilityExpr;
      testSloErrorBudgetExhaustedExpr = shrinkSloWindow sloErrorBudgetExhaustedExpr;
      # The registry's own objectives name real endpoints, so the test builds
      # its own through the same helper the rules use. The shape under test is
      # the join, not the seeded constants: one endpoint over the shared
      # default, one under it, and one that is over the default yet inside its
      # own larger objective -- the dsm case, and the only one that can tell a
      # per-application comparison apart from a global one.
      testObjectiveRules = map latencyObjectiveRule [
        {
          endpoint = "over.example";
          sloClass = "internal";
          seconds = 0.25;
        }
        {
          endpoint = "under.example";
          sloClass = "internal";
          seconds = 0.25;
        }
        {
          endpoint = "roomy.example";
          sloClass = "internal";
          seconds = 0.5;
        }
        # The window-gate case below breaches every one of these; whether its
        # alert appears is decided by the gate alone.
        {
          endpoint = "mature.example";
          sloClass = "internal";
          seconds = 0.25;
        }
        {
          endpoint = "grew.example";
          sloClass = "internal";
          seconds = 0.25;
        }
        {
          endpoint = "new.example";
          sloClass = "internal";
          seconds = 0.25;
        }
        {
          endpoint = "shrunk.example";
          sloClass = "internal";
          seconds = 0.25;
        }
      ];
      # As with latency objectives, make the tests exercise the production
      # rule generator rather than a hand-written lookalike expression.
      testExcusalRules = map excusalRule [
        {
          endpoint = "excused.example";
          sloClass = "internal";
          excusalReference = "test-excused";
          signal = "test-excused";
        }
        {
          endpoint = "unexcused.example";
          sloClass = "internal";
          excusalReference = "test-unexcused";
          signal = "test-unexcused";
        }
        {
          endpoint = "two-signal.example";
          sloClass = "internal";
          excusalReference = "test-two-signal-active";
          signal = "test-two-signal-active";
        }
        {
          endpoint = "two-signal.example";
          sloClass = "internal";
          excusalReference = "test-two-signal-inactive";
          signal = "test-two-signal-inactive";
        }
      ];
      testRules = pkgs.writeText "observability-slo-test-rules.json" (
        builtins.toJSON {
          groups = [
            {
              name = "observability-slo-test";
              interval = "1m";
              rules =
                testExcusalRules
                ++ [
                  {
                    record = "endpoint:excused";
                    expr = endpointExcusedExpr;
                  }
                  {
                    record = "endpoint:probe_success_unexcused";
                    expr = testProbeSuccessUnexcusedExpr;
                  }
                  {
                    record = "endpoint:good_minutes_7d";
                    expr = testGoodMinutesExpr;
                  }
                  {
                    record = "endpoint:counted_minutes_7d";
                    expr = testCountedMinutesExpr;
                  }
                  {
                    record = "endpoint:availability_7d";
                    expr = testAvailabilityUnexcusedExpr;
                  }
                  {
                    record = "endpoint:availability_raw_7d";
                    expr = testRawAvailabilityExpr;
                  }
                  {
                    record = "endpoint:excused_seconds_7d";
                    expr = testExcusedSecondsExpr;
                  }
                  {
                    record = "endpoint:error_budget_remaining_7d";
                    expr = endpointErrorBudgetRemainingExpr;
                  }
                  {
                    record = "endpoint:latency_p95_7d";
                    expr = testLatencyExpr;
                  }
                ]
                ++ testObjectiveRules
                ++ [
                  {
                    # Keep the focused cases below tied to the exact shipped
                    # selectors. The production rules add their normal `for`.
                    alert = "DnsProbeFailed";
                    expr = canonicalDnsProbeAlertExpr;
                  }
                  {
                    alert = "DnsDiagnosticAssertionFailed";
                    expr = dnsDiagnosticAlertExpr;
                  }
                  {
                    alert = "UnboundStatsCollectionFailed";
                    expr = unboundStatsCollectionAlertExpr;
                  }
                ];
            }
          ];
        }
      );
      testSuite = pkgs.writeText "observability-slo-tests.json" (
        builtins.toJSON {
          rule_files = [ testRules ];
          evaluation_interval = "1m";
          tests = [
            # Two diagnostic contracts share a resolver. A full-label result
            # must retain the failed UDP assertion only; the canonical job is
            # healthy and cannot be pulled into this diagnostic alert.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-dns",instance="link",resolver="link"}'';
                  values = "1";
                }
                {
                  series = ''up{job="blackbox-dns",instance="link",resolver="link"}'';
                  values = "1";
                }
                {
                  series = ''probe_success{job="blackbox-dns-checks",instance="link",resolver="link",layer="blocky",vantage="link",transport="udp",ip_family="ip4",check="public-positive"}'';
                  values = "0";
                }
                {
                  series = ''up{job="blackbox-dns-checks",instance="link",resolver="link",layer="blocky",vantage="link",transport="udp",ip_family="ip4",check="public-positive"}'';
                  values = "1";
                }
                {
                  series = ''probe_success{job="blackbox-dns-checks",instance="link",resolver="link",layer="blocky",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                  values = "1";
                }
                {
                  series = ''up{job="blackbox-dns-checks",instance="link",resolver="link",layer="blocky",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                  values = "1";
                }
                {
                  series = ''up{job="unbound",instance="link",resolver="link"}'';
                  values = "1";
                }
                {
                  series = ''unbound_up{job="unbound",instance="link",resolver="link"}'';
                  values = "0";
                }
              ];
              promql_expr_test = [
                {
                  expr = canonicalDnsProbeAlertExpr;
                  eval_time = "0m";
                  exp_samples = [ ];
                }
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''probe_success{job="blackbox-dns-checks",instance="link",resolver="link",layer="blocky",vantage="link",transport="udp",ip_family="ip4",check="public-positive"}'';
                      value = 0;
                    }
                  ];
                }
                {
                  expr = unboundStatsCollectionAlertExpr;
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''up{job="unbound",instance="link",resolver="link"}'';
                      value = 1;
                    }
                  ];
                }
              ];
            }
            # No scrape and no probe result must remain absent: the fallback is
            # derived from `up`, never a synthetic fleet-wide zero.
            {
              interval = "1m";
              input_series = [ ];
              promql_expr_test = [
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "0m";
                  exp_samples = [ ];
                }
              ];
            }
            # A down exporter has no diagnostic result, but its zero-valued
            # `up` fallback must still fire the assertion alert. The Unbound
            # collection alert must not duplicate the generic scrape-down
            # signal when its exporter is unreachable.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''up{job="blackbox-dns-checks",instance="link",resolver="link",layer="unbound",vantage="link",transport="udp",ip_family="ip4",check="public-positive"}'';
                  values = "0";
                }
                {
                  series = ''up{job="unbound",instance="link",resolver="link"}'';
                  values = "0";
                }
              ];
              promql_expr_test = [
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''{job="blackbox-dns-checks",instance="link",resolver="link",layer="unbound",vantage="link",transport="udp",ip_family="ip4",check="public-positive"}'';
                      value = 0;
                    }
                  ];
                }
                {
                  expr = unboundStatsCollectionAlertExpr;
                  eval_time = "0m";
                  exp_samples = [ ];
                }
              ];
            }
            # `up=1` without the required status metric is not healthy. The
            # stale sample exercises the same contract after a formerly valid
            # metric disappears, and the final sample proves recovery clears
            # both alerts without changing their `for` duration.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''up{job="blackbox-dns-checks",instance="link",resolver="link",layer="dnscrypt",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                  values = "1 1 1";
                }
                {
                  series = ''probe_success{job="blackbox-dns-checks",instance="link",resolver="link",layer="dnscrypt",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                  values = "_ stale 1";
                }
                {
                  series = ''up{job="unbound",instance="link",resolver="link"}'';
                  values = "1 1 1";
                }
                {
                  series = ''unbound_up{job="unbound",instance="link",resolver="link"}'';
                  values = "_ stale 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''{job="blackbox-dns-checks",instance="link",resolver="link",layer="dnscrypt",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                      value = 0;
                    }
                  ];
                }
                {
                  expr = unboundStatsCollectionAlertExpr;
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''up{job="unbound",instance="link",resolver="link"}'';
                      value = 1;
                    }
                  ];
                }
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "1m";
                  exp_samples = [
                    {
                      labels = ''{job="blackbox-dns-checks",instance="link",resolver="link",layer="dnscrypt",vantage="link",transport="tcp",ip_family="ip4",check="public-positive"}'';
                      value = 0;
                    }
                  ];
                }
                {
                  expr = unboundStatsCollectionAlertExpr;
                  eval_time = "1m";
                  exp_samples = [
                    {
                      labels = ''up{job="unbound",instance="link",resolver="link"}'';
                      value = 1;
                    }
                  ];
                }
                {
                  expr = dnsDiagnosticAlertExpr;
                  eval_time = "2m";
                  exp_samples = [ ];
                }
                {
                  expr = unboundStatsCollectionAlertExpr;
                  eval_time = "2m";
                  exp_samples = [ ];
                }
              ];
            }
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-internal",instance="x",endpoint="x.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 _ 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="x",endpoint="x.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 1 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:availability_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:availability_7d{endpoint="x.example",slo_class="internal"}'';
                      value = 1;
                    }
                  ];
                }
              ];
            }
            # Per-signal rules retain their signal label until this aggregate:
            # one active signal must excuse the endpoint even while another is
            # inactive, without the rules colliding on a label set.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-internal",instance="two-signal.example",endpoint="two-signal.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "0";
                }
                {
                  series = ''up{job="blackbox-internal",instance="two-signal.example",endpoint="two-signal.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1";
                }
                {
                  series = ''excusal_active{signal="test-two-signal-active"}'';
                  values = "1";
                }
                {
                  series = ''excusal_active{signal="test-two-signal-inactive"}'';
                  values = "0";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:excusal_signal";
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''endpoint:excusal_signal{endpoint="two-signal.example",slo_class="internal",excusal="test-two-signal-active",signal="test-two-signal-active"}'';
                      value = 1;
                    }
                    {
                      labels = ''endpoint:excusal_signal{endpoint="two-signal.example",slo_class="internal",excusal="test-two-signal-inactive",signal="test-two-signal-inactive"}'';
                      value = 0;
                    }
                  ];
                }
                {
                  expr = "endpoint:excused";
                  eval_time = "0m";
                  exp_samples = [
                    {
                      labels = ''endpoint:excused{endpoint="two-signal.example",slo_class="internal"}'';
                      value = 1;
                    }
                  ];
                }
                {
                  expr = testProbeSuccessUnexcusedExpr;
                  eval_time = "0m";
                  exp_samples = [ ];
                }
              ];
            }
            # Error-budget exhaustion still waits for a meaningful amount of
            # unexcused history. This endpoint is live and eligible at both
            # sides of the shortened window, with a negative budget, but only
            # four counted minutes -- well below production's 2,520-minute
            # threshold -- so the production alert expression must stay empty.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-internal",instance="sparse.example",endpoint="sparse.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "0 0 0 0 0 0 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="sparse.example",endpoint="sparse.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 1 1 1 1 1 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:counted_minutes_7d";
                  eval_time = "6m";
                  exp_samples = [
                    {
                      labels = ''endpoint:counted_minutes_7d{endpoint="sparse.example",slo_class="internal"}'';
                      # PromQL range selectors are left-open/right-closed, so
                      # [3m] at t=6m contains the samples at t=4m, 5m, and 6m.
                      value = 3;
                    }
                  ];
                }
                {
                  expr = testSloErrorBudgetBreachAndEligibilityExpr;
                  eval_time = "6m";
                  exp_samples = [
                    {
                      labels = ''endpoint:error_budget_remaining_7d{endpoint="sparse.example",slo_class="internal"}'';
                      value = -65.66666666666667;
                    }
                  ];
                }
                {
                  expr = testSloErrorBudgetExhaustedExpr;
                  eval_time = "6m";
                  exp_samples = [ ];
                }
              ];
            }
            # Excused failures disappear from both the numerator and the
            # denominator. An otherwise identical unexcused failure remains in
            # both, so this distinguishes a real time exclusion from merely
            # overwriting failed samples with success.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-internal",instance="excused.example",endpoint="excused.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 0 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="excused.example",endpoint="excused.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 1 1";
                }
                {
                  series = ''excusal_active{signal="test-excused"}'';
                  values = "0 1 0";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="unexcused.example",endpoint="unexcused.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 0 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="unexcused.example",endpoint="unexcused.example",slo_class="internal",scope="internal",resolver="link"}'';
                  values = "1 1 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:good_minutes_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:good_minutes_7d{endpoint="excused.example",slo_class="internal"}'';
                      value = 2;
                    }
                    {
                      labels = ''endpoint:good_minutes_7d{endpoint="unexcused.example",slo_class="internal"}'';
                      value = 2;
                    }
                  ];
                }
                {
                  expr = "endpoint:counted_minutes_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:counted_minutes_7d{endpoint="excused.example",slo_class="internal"}'';
                      value = 2;
                    }
                    {
                      labels = ''endpoint:counted_minutes_7d{endpoint="unexcused.example",slo_class="internal"}'';
                      value = 3;
                    }
                  ];
                }
                {
                  expr = "endpoint:availability_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:availability_7d{endpoint="excused.example",slo_class="internal"}'';
                      value = 1;
                    }
                    {
                      labels = ''endpoint:availability_7d{endpoint="unexcused.example",slo_class="internal"}'';
                      value = 0.6666666666666666;
                    }
                  ];
                }
                {
                  expr = "endpoint:availability_raw_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:availability_raw_7d{endpoint="excused.example",slo_class="internal"}'';
                      value = 0.6666666666666666;
                    }
                    {
                      labels = ''endpoint:availability_raw_7d{endpoint="unexcused.example",slo_class="internal"}'';
                      value = 0.6666666666666666;
                    }
                  ];
                }
                {
                  expr = "endpoint:excused_seconds_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:excused_seconds_7d{endpoint="excused.example",slo_class="internal"}'';
                      value = 60;
                    }
                  ];
                }
                {
                  # At t=1m the excused endpoint is failing but suppressed;
                  # the identically failing unexcused endpoint remains down.
                  expr = endpointDownExpr;
                  eval_time = "1m";
                  exp_samples = [
                    {
                      labels = ''endpoint:probe_success_unexcused{endpoint="unexcused.example",slo_class="internal"}'';
                      value = 0;
                    }
                  ];
                }
              ];
            }
            # A canonical host with several routes emits one probe series per
            # path. The rule has to keep collapsing those into a single series
            # per endpoint -- alerts and dashboards key on `endpoint` alone --
            # and it has to take the worst route, because a broken `/s/` is a
            # user-visible failure even while `/` answers.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_success{job="blackbox-internal",instance="one.example",endpoint="one.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="one.example",endpoint="one.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="many.example",endpoint="many.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1";
                }
                {
                  series = ''up{job="blackbox-internal",instance="many.example",endpoint="many.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="many.example",endpoint="many.example",slo_class="internal",scope="internal",resolver="link",path="/s/"}'';
                  values = "0 0 0";
                }
                {
                  series = ''up{job="blackbox-internal",instance="many.example",endpoint="many.example",slo_class="internal",scope="internal",resolver="link",path="/s/"}'';
                  values = "1 1 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:availability_7d";
                  eval_time = "2m";
                  exp_samples = [
                    {
                      labels = ''endpoint:availability_7d{endpoint="many.example",slo_class="internal"}'';
                      value = 0;
                    }
                    {
                      labels = ''endpoint:availability_7d{endpoint="one.example",slo_class="internal"}'';
                      value = 1;
                    }
                  ];
                }
              ];
            }
            # A probe that times out records the full timeout as its duration,
            # so an unfiltered percentile reports an outage as a latency
            # regression. Only successful probes may reach the quantile.
            # `timeout.example` answers in 50ms whenever it answers at all and
            # has to read 50ms even though an 8s timeout sits inside the
            # window; `slow.example` proves a genuinely slow *success* is still
            # counted, so the filter cannot be mistaken for a ceiling; and
            # `down.example`, failing throughout, has to leave the latency SLI
            # entirely rather than report 8s -- availability already owns it.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="timeout.example",endpoint="timeout.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.05 0.05 8 0.05 0.05";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="timeout.example",endpoint="timeout.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 0 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="slow.example",endpoint="slow.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1.5 1.5 1.5 1.5 1.5";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="slow.example",endpoint="slow.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="down.example",endpoint="down.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "8 8 8 8 8";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="down.example",endpoint="down.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0 0 0 0 0";
                }
              ];
              promql_expr_test = [
                {
                  expr = "endpoint:latency_p95_7d";
                  eval_time = "4m";
                  exp_samples = [
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="slow.example",slo_class="internal"}'';
                      value = 1.5;
                    }
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="timeout.example",slo_class="internal"}'';
                      value = 0.05;
                    }
                  ];
                }
              ];
            }
            # The latency alert no longer embeds a number: it joins the SLI
            # against a per-endpoint objective series. Three endpoints pin what
            # the join has to do. `over.example` at 400ms against a 250ms
            # objective must appear; `under.example` at 200ms against the same
            # objective must not; and `roomy.example`, also at 400ms but held
            # to 500ms of its own, must not either -- it is the one case a
            # single global threshold could not express, and the reason the
            # objective is a series instead of an interpolated constant.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="over.example",endpoint="over.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="over.example",endpoint="over.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="under.example",endpoint="under.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.2 0.2 0.2 0.2 0.2";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="under.example",endpoint="under.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="roomy.example",endpoint="roomy.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="roomy.example",endpoint="roomy.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1";
                }
              ];
              promql_expr_test = [
                {
                  expr = sloLatencyBreachExpr "internal";
                  eval_time = "4m";
                  # No `__name__`: a binary comparison with `on (...)` drops the
                  # metric name from the result, so the breach arrives as bare
                  # join labels.
                  exp_samples = [
                    {
                      labels = ''{endpoint="over.example",slo_class="internal"}'';
                      value = 0.4;
                    }
                  ];
                }
                # The objectives themselves, so a rule that silently stopped
                # emitting one would fail here rather than turn the join above
                # into a quiet no-match.
                {
                  expr = "endpoint:latency_objective_seconds";
                  eval_time = "4m";
                  exp_samples = [
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="grew.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="mature.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="new.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="over.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="roomy.example",slo_class="internal"}'';
                      value = 0.5;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="shrunk.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                    {
                      labels = ''endpoint:latency_objective_seconds{endpoint="under.example",slo_class="internal"}'';
                      value = 0.25;
                    }
                  ];
                }
              ];
            }
            # The window gate, which decides whether an endpoint has enough
            # history to be alerted on at all. All four endpoints here breach
            # their 250ms objective, so the alert's presence is entirely the
            # gate's doing. `mature.example` has two sub-series that both span
            # the window and must alert. `grew.example` is the regression: one
            # mature route answering in 50ms and one one-minute-old route
            # whose two samples put the endpoint's `max by` p95 at 1.6s
            # -- exactly the radarr shape -- and it must stay silent, which the
            # sibling-satisfied `min by` gate did not do. `new.example` is a
            # wholly new endpoint and must stay silent as it always has.
            # `shrunk.example` lost a route six minutes ago and must keep
            # alerting, because a removal is not a reason to go permanently
            # blind. Removal also has to leave the SLI itself, which the
            # latency rule's trailing liveness `and` already does.
            {
              interval = "1m";
              input_series = [
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="mature.example",endpoint="mature.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="mature.example",endpoint="mature.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1 1 1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="mature.example",endpoint="mature.example",slo_class="internal",scope="internal",resolver="impa",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="mature.example",endpoint="mature.example",slo_class="internal",scope="internal",resolver="impa",path="/"}'';
                  values = "1 1 1 1 1 1 1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="grew.example",endpoint="grew.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.05 0.05 0.05 0.05 0.05 0.05 0.05 0.05 0.05 0.05 0.05";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="grew.example",endpoint="grew.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1 1 1 1 1 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="grew.example",endpoint="grew.example",slo_class="internal",scope="internal",resolver="impa",path="/ping"}'';
                  values = "_ _ _ _ _ _ _ _ _ 1.6 1.6";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="grew.example",endpoint="grew.example",slo_class="internal",scope="internal",resolver="impa",path="/ping"}'';
                  values = "_ _ _ _ _ _ _ _ _ 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="new.example",endpoint="new.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "_ _ _ _ _ _ _ _ _ 1.6 1.6";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="new.example",endpoint="new.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "_ _ _ _ _ _ _ _ _ 1 1";
                }
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="shrunk.example",endpoint="shrunk.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="shrunk.example",endpoint="shrunk.example",slo_class="internal",scope="internal",resolver="link",path="/"}'';
                  values = "1 1 1 1 1 1 1 1 1 1 1";
                }
                # Retired at t=4m: past the 5m lookback at evaluation time, so
                # it is gone from the current vector while still present three
                # minutes back, which is precisely the shape `==` would have
                # mistaken for a missing sub-series.
                {
                  series = ''probe_duration_seconds{job="blackbox-internal",instance="shrunk.example",endpoint="shrunk.example",slo_class="internal",scope="internal",resolver="impa",path="/"}'';
                  values = "0.4 0.4 0.4 0.4 0.4";
                }
                {
                  series = ''probe_success{job="blackbox-internal",instance="shrunk.example",endpoint="shrunk.example",slo_class="internal",scope="internal",resolver="impa",path="/"}'';
                  values = "1 1 1 1 1";
                }
              ];
              promql_expr_test = [
                # The gate on its own, because `SloErrorBudgetExhausted` joins
                # the same expression and is not otherwise covered here. Its
                # value is the current sub-series count, which is what makes
                # the two eligible endpoints distinguishable at a glance.
                {
                  expr = shrinkSloWindow sloWindowEligibility;
                  eval_time = "10m";
                  exp_samples = [
                    {
                      labels = ''{endpoint="mature.example",slo_class="internal"}'';
                      value = 2;
                    }
                    {
                      labels = ''{endpoint="shrunk.example",slo_class="internal"}'';
                      value = 1;
                    }
                  ];
                }
                {
                  expr = shrinkSloWindow (sloLatencyAlertExpr "internal");
                  eval_time = "10m";
                  exp_samples = [
                    {
                      labels = ''{endpoint="mature.example",slo_class="internal"}'';
                      value = 0.4;
                    }
                    {
                      labels = ''{endpoint="shrunk.example",slo_class="internal"}'';
                      value = 0.4;
                    }
                  ];
                }
                # The SLI the gate is protecting the alert from: `grew.example`
                # really does read 1.6s here, so the case fails for the right
                # reason rather than because the breach never happened.
                {
                  expr = "endpoint:latency_p95_7d";
                  eval_time = "10m";
                  exp_samples = [
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="grew.example",slo_class="internal"}'';
                      value = 1.6;
                    }
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="mature.example",slo_class="internal"}'';
                      value = 0.4;
                    }
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="new.example",slo_class="internal"}'';
                      value = 1.6;
                    }
                    {
                      labels = ''endpoint:latency_p95_7d{endpoint="shrunk.example",slo_class="internal"}'';
                      value = 0.4;
                    }
                  ];
                }
              ];
            }
          ];
        }
      );
    in
    {
      checks.prometheus-slo-rules =
        pkgs.runCommand "prometheus-slo-rules-check" { nativeBuildInputs = [ pkgs.prometheus.cli ]; }
          ''
            promtool test rules ${testSuite}
            touch "$out"
          '';

      # The per-route probe modules are generated from the registry, so a
      # contract nobody has written by hand still has to be something the
      # exporter accepts. Hand the whole generated module set to Blackbox's own
      # config check rather than trusting the shape.
      checks.blackbox-probe-modules =
        let
          yaml = pkgs.formats.yaml { };
        in
        pkgs.runCommand "blackbox-probe-modules-check"
          { nativeBuildInputs = [ pkgs.prometheus-blackbox-exporter ]; }
          ''
            blackbox_exporter --config.check \
              --config.file=${yaml.generate "blackbox-observability.yaml" { modules = blackboxModules; }}
            touch "$out"
          '';
    };

  configurations.nixos.link.module =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (observability.endpoints)
        alloy
        blackbox
        blocky
        dnscrypt
        grafana
        homepage
        loki
        node
        prometheus
        unbound
        ;

      yaml = pkgs.formats.yaml { };
      nodeScrapeConfigs = map (target: {
        job_name = "${target.hostName}-node";
        static_configs = [
          {
            targets = [ "${target.scrapeAddress}:${toString node.port}" ];
            labels.instance = target.hostName;
          }
        ];
      }) nodeEntries;
      blockyScrapeTargets = map (
        resolver:
        let
          scrapeAddress =
            if resolver.registryName == observability.hubHost then blocky.backendAddress else resolver.lan;
        in
        {
          targets = [ "${scrapeAddress}:${toString blocky.port}" ];
          labels = {
            instance = resolver.hostName;
            resolver = resolver.hostName;
          };
        }
      ) resolverEntries;
      dnscryptScrapeTargets = map (
        resolver:
        let
          scrapeAddress =
            if resolver.registryName == observability.hubHost then dnscrypt.backendAddress else resolver.lan;
        in
        {
          targets = [ "${scrapeAddress}:${toString dnscrypt.port}" ];
          labels = {
            instance = resolver.hostName;
            resolver = resolver.hostName;
          };
        }
      ) resolverEntries;
      unboundScrapeTargets = map (
        resolver:
        let
          scrapeAddress =
            if resolver.registryName == observability.hubHost then unbound.backendAddress else resolver.lan;
        in
        {
          targets = [ "${scrapeAddress}:${toString unbound.port}" ];
          labels = {
            instance = resolver.hostName;
            resolver = resolver.hostName;
          };
        }
      ) resolverEntries;
      blackboxConfig = yaml.generate "blackbox-observability.yaml" { modules = blackboxModules; };

      # `blackbox-dns` is intentionally kept separate: it tests the generated
      # `grafana.nyc.finnrut.is` private publication record and feeds the
      # canonical resolver-availability alert. These bounded checks use a
      # public positive fixture to diagnose the Blocky -> Unbound -> dnscrypt
      # layers without affecting that availability logic.
      dnsCheckTransports = [
        "udp"
        "tcp"
      ];
      mkDnsCheckTarget =
        {
          resolver,
          layer,
          vantage,
          transport,
          target,
          exporter ? "${blackbox.backendAddress}:${toString blackbox.port}",
        }:
        {
          targets = [ target ];
          labels = {
            inherit
              resolver
              layer
              vantage
              transport
              ;
            instance = resolver;
            ip_family = "ip4";
            check = "public-positive";
            __probe_module = dnsCheckModuleName transport;
          }
          // lib.optionalAttrs (exporter != null) {
            __blackbox_exporter = exporter;
          };
        };
      blockyDnsCheckTargets = lib.concatMap (
        resolverName:
        let
          resolver = hostRegistry.${resolverName}.hostName;
        in
        map (
          transport:
          mkDnsCheckTarget {
            inherit resolver transport;
            layer = "blocky";
            vantage = "link";
            target = "${hostRegistry.${resolverName}.homeAddress}:53";
          }
        ) dnsCheckTransports
      ) publicationSite.internalDnsHosts;
      localLayerDnsCheckTargets =
        lib.concatMap
          (
            layer:
            let
              port = if layer == "unbound" then 5335 else 6000;
            in
            map (
              transport:
              mkDnsCheckTarget {
                resolver = observability.hubHost;
                inherit layer transport;
                vantage = "link";
                target = "127.0.0.1:${toString port}";
              }
            ) dnsCheckTransports
          )
          [
            "unbound"
            "dnscrypt"
          ]
        ++
          lib.concatMap
            (
              layer:
              let
                port = if layer == "unbound" then 5335 else 6000;
              in
              map (
                transport:
                mkDnsCheckTarget {
                  resolver = hostRegistry.impa.hostName;
                  inherit layer transport;
                  vantage = "impa";
                  target = "127.0.0.1:${toString port}";
                  # This internal scrape label selects Impa's LAN-bound exporter;
                  # it never survives relabelling into a metric label.
                  exporter = "${hostRegistry.impa.homeAddress}:${toString blackbox.port}";
                }
              ) dnsCheckTransports
            )
            [
              "unbound"
              "dnscrypt"
            ];
      dnsCheckTargets = blockyDnsCheckTargets ++ localLayerDnsCheckTargets;

      # A job either names one module for every target (`module`) or lets each
      # target select its own through a label (`moduleLabel`), never both: two
      # sources for `__param_module` would silently make one of them dead.
      mkBlackboxScrape =
        {
          name,
          module ? null,
          moduleLabel ? null,
          targets,
          instanceLabel ? "endpoint",
          exporterLabel ? null,
          scrapeInterval ? null,
          scrapeTimeout ? null,
        }:
        assert (module == null) != (moduleLabel == null);
        {
          job_name = "blackbox-${name}";
          metrics_path = "/probe";
          static_configs = targets;
          relabel_configs =
            lib.optional (moduleLabel != null) {
              # `valid_status_codes` lives in the module, so a per-route status
              # contract can only reach Blackbox as a module name. The target
              # carries that name in a `__`-prefixed label, which Prometheus
              # drops once relabelling is done -- the selector never becomes a
              # series dimension, and the label set stays what the targets
              # themselves declare.
              source_labels = [ moduleLabel ];
              target_label = "__param_module";
            }
            ++ [
              {
                source_labels = [ "__address__" ];
                target_label = "__param_target";
              }
              {
                # Keep transport addresses out of Prometheus's public identity
                # label. Dashboards and alerts should name the logical endpoint
                # (or resolver), never its current IP/port/URL.
                source_labels = [ instanceLabel ];
                target_label = "instance";
              }
            ]
            ++ lib.optional (exporterLabel == null) {
              target_label = "__address__";
              replacement = "${blackbox.backendAddress}:${toString blackbox.port}";
            }
            ++ lib.optional (exporterLabel != null) {
              # A target may use a tightly scoped remote exporter (for an
              # Impa-local layer probe) while ordinary targets continue to use
              # Link's loopback exporter.
              source_labels = [ exporterLabel ];
              target_label = "__address__";
            };
        }
        // lib.optionalAttrs (module != null) { params.module = [ module ]; }
        // lib.optionalAttrs (scrapeInterval != null) { scrape_interval = scrapeInterval; }
        // lib.optionalAttrs (scrapeTimeout != null) { scrape_timeout = scrapeTimeout; };

      safeInstanceName =
        value:
        builtins.isString value
        && builtins.match "[A-Za-z0-9][A-Za-z0-9.-]*" value != null
        && builtins.match "([0-9]{1,3}\\.){3}[0-9]{1,3}" value == null;
      scrapeHasSafeInstance =
        scrape:
        let
          staticConfigs = scrape.static_configs or [ ];
          explicitInstancesSafe = lib.all (
            static:
            let
              instance = static.labels.instance or null;
            in
            instance != null && safeInstanceName instance
          ) staticConfigs;
          derivedInstanceSafe = lib.any (
            rule:
            (rule.target_label or null) == "instance"
            && lib.elem (rule.source_labels or [ ]) [
              [ "endpoint" ]
              [ "resolver" ]
            ]
          ) (scrape.relabel_configs or [ ]);
        in
        explicitInstancesSafe || derivedInstanceSafe;

      # Blackbox targets are identified only by their static labels: the probe
      # URL lands in `__param_target` and `__address__` is rewritten to the
      # exporter, so two targets sharing a label set share a series and
      # overwrite each other every scrape. Multi-route hosts hit this, which is
      # why internal probes carry `path`.
      blackboxScrapeHasDistinctTargets =
        scrape:
        let
          # Compare only the labels that survive relabelling. A `__`-prefixed
          # selector such as `__probe_module` is dropped before the sample is
          # stored, so it cannot be what tells two series apart -- counting it
          # would let a duplicate label set back in behind a differing module.
          identities = map (
            static: lib.filterAttrs (name: _: !lib.hasPrefix "__" name) (static.labels or { })
          ) (scrape.static_configs or [ ]);
        in
        !(lib.hasPrefix "blackbox-" scrape.job_name)
        || lib.length identities == lib.length (lib.unique identities);

      # Every Blackbox target has to resolve to a module that exists, whether
      # the job names one for all of them or each target selects its own. An
      # unknown module name is not a config error the exporter refuses: it
      # answers every probe with a failure, which reads on a dashboard exactly
      # like the endpoint being down.
      blackboxScrapeModuleResolvable =
        scrape:
        let
          moduleSelector = lib.findFirst (rule: (rule.target_label or null) == "__param_module") null (
            scrape.relabel_configs or [ ]
          );
          jobModules = scrape.params.module or [ ];
          targetModules = map (static: static.labels.${lib.head moduleSelector.source_labels} or null) (
            scrape.static_configs or [ ]
          );
        in
        !(lib.hasPrefix "blackbox-" scrape.job_name)
        || (
          if moduleSelector == null then
            jobModules != [ ] && lib.all (name: lib.hasAttr name blackboxModules) jobModules
          else
            lib.all (name: name != null && lib.hasAttr name blackboxModules) targetModules
        );

      # `on (endpoint, slo_class)` drops any left-hand series with no match on
      # the right, so an endpoint that is probed but has no objective series is
      # not a loud failure: the alert simply can never fire for it, and the
      # dashboard still shows a healthy green SLI. That is the same class of
      # silent hole the per-application objective exists to close, so refuse to
      # build rather than ship it. Derived from the probes actually configured,
      # not from the registry the rules were generated from, so a divergence
      # between the two is what trips it.
      probedSloIdentities = lib.unique (
        map (probe: {
          inherit (probe.labels) endpoint slo_class;
        }) internalProbes
      );
      objectiveSloIdentities = map (rule: {
        inherit (rule.labels) endpoint slo_class;
      }) latencyObjectiveRules;
      everyProbedEndpointHasObjective = lib.all (
        identity: lib.elem identity objectiveSloIdentities
      ) probedSloIdentities;

      endpointDependencyRules = map (
        identity:
        let
          routes = builtins.filter (route: route.canonical == identity.endpoint) (
            builtins.attrValues serviceInventory.routes
          );
          backendHosts = lib.unique (map (route: hostRegistry.${route.backend.host}.hostName) routes);
          sites = lib.unique (map (route: route.site) routes);
        in
        {
          record = "endpoint:alert_dependencies";
          expr = "vector(1)";
          labels =
            identity
            // {
              probe_exporter = observability.hubHost;
              access_path = if localCutover then "published" else "direct";
            }
            // lib.optionalAttrs (builtins.length backendHosts == 1) {
              backend_host = builtins.head backendHosts;
            }
            // lib.optionalAttrs (builtins.length sites == 1) {
              site = builtins.head sites;
            };
        }
      ) probedSloIdentities;

      recordingAndAlertRules = yaml.generate "observability-rules.yaml" {
        groups = [
          {
            name = "observability-slo";
            interval = "1m";
            rules =
              excusalRules
              ++ endpointDependencyRules
              ++ [
                {
                  record = "endpoint:excused";
                  expr = endpointExcusedExpr;
                }
                {
                  record = "endpoint:probe_success_unexcused";
                  expr = endpointProbeSuccessUnexcused;
                }
                {
                  record = "endpoint:good_minutes_7d";
                  expr = endpointGoodMinutesExpr;
                }
                {
                  record = "endpoint:counted_minutes_7d";
                  expr = endpointCountedMinutesExpr;
                }
                {
                  record = "endpoint:availability_7d";
                  # Since 2026-09-10 this excludes excused minutes rather than
                  # reporting raw probe availability. The new recorded inputs
                  # replace their history within one seven-day window, so the
                  # meaning self-heals without a data migration; masking both
                  # numerator and denominator keeps excused time out of the SLO.
                  expr = endpointAvailabilityUnexcusedExpr;
                }
                {
                  record = "endpoint:availability_raw_7d";
                  # A removed probe otherwise keeps producing a rolling value
                  # until its last sample ages out of the range vector.
                  # Resolver/path copies are implementation details: one endpoint
                  # gets one conservative SLO series, using its worst view.
                  # The subquery evaluates one effective status per minute. Its
                  # `up` fallback counts a failed Blackbox scrape as downtime
                  # instead of letting absent probe samples improve the average.
                  # That collapse has to happen *inside* the subquery: the two
                  # fallback branches differ only in `__name__`, which
                  # `avg_over_time` drops, so any window holding both aborts the
                  # rule with "vector cannot contain metrics with the same
                  # labelset" and the whole dashboard reads NO DATA.
                  expr = endpointAvailabilityExpr;
                }
                {
                  record = "endpoint:excused_seconds_7d";
                  expr = endpointExcusedSecondsExpr;
                }
                {
                  record = "endpoint:error_budget_remaining_7d";
                  expr = endpointErrorBudgetRemainingExpr;
                }
                {
                  record = "endpoint:latency_p95_7d";
                  expr = endpointLatencyExpr;
                }
              ]
              ++ latencyObjectiveRules;
          }
          {
            name = "observability-alerts";
            interval = "1m";
            rules = [
              {
                alert = "NixOSHostExporterDown";
                expr = "up{${requiredNodeJobSelector}} == 0";
                for = "5m";
                labels.severity = "critical";
                labels.backend_host = "{{ $labels.instance }}";
                annotations.summary = "Node exporter on {{ $labels.instance }} is unreachable";
              }
              {
                alert = "PrometheusScrapeTargetDown";
                expr = ''up{job!~"blackbox|blackbox-.*|${nodeJobRegex}|scraparr|tautulli-exporter|minecraft-paper"} == 0'';
                for = "10m";
                labels.severity = "warning";
                annotations.summary = "Prometheus cannot scrape {{ $labels.job }}";
              }
              {
                alert = "BlackboxExporterDown";
                expr = ''up{job="blackbox"} == 0'';
                for = "1m";
                labels = {
                  severity = "critical";
                  probe_exporter = observability.hubHost;
                };
                annotations.summary = "Blackbox exporter on {{ $labels.instance }} is unreachable";
                annotations.description = "Check prometheus-blackbox-exporter on the probe host before investigating dependent endpoints.";
                annotations.runbook = endpointRunbook;
              }
              {
                alert = "DnsProbeFailed";
                expr = canonicalDnsProbeAlertExpr;
                for = "5m";
                labels.severity = "warning";
                annotations.summary = "DNS validation probe failed through {{ $labels.resolver }}";
              }
              {
                alert = "AllDnsProbesFailed";
                # Inventory cardinality must not be part of the failure
                # condition: this remains correct when resolvers are added or
                # removed.
                expr = ''max(min by (resolver) ((probe_success{job="blackbox-dns"} and (up{job="blackbox-dns"} == 1)) or up{job="blackbox-dns"})) == 0'';
                for = "1m";
                labels.severity = "critical";
                annotations.summary = "Every NYC internal DNS probe is failing";
                labels.site = publicationSiteName;
              }
              {
                alert = "DnsDiagnosticAssertionFailed";
                # Never aggregate diagnostic contracts: default exact-label
                # matching retains resolver/layer/vantage/transport/ip_family/check.
                expr = dnsDiagnosticAlertExpr;
                for = "5m";
                labels.severity = "warning";
                annotations.summary = "Diagnostic DNS assertion failed for {{ $labels.resolver }} {{ $labels.layer }} via {{ $labels.vantage }}";
                annotations.description = "{{ $labels.transport }}/{{ $labels.ip_family }} {{ $labels.check }} assertion is failing or its Blackbox scrape is unreachable.";
              }
              {
                alert = "UnboundStatsCollectionFailed";
                # A reachable exporter reporting unbound_up=0 is distinct from
                # a missing exporter scrape, which remains missing telemetry.
                expr = unboundStatsCollectionAlertExpr;
                for = "5m";
                labels.severity = "warning";
                annotations.summary = "Unbound statistics collection failed on {{ $labels.resolver }}";
              }
              {
                alert = "DnsBlockingStopped";
                expr = "min by (resolver) (blocky_blocking_enabled) == 0";
                for = "5m";
                labels.severity = "warning";
                annotations.summary = "Blocky filtering stopped on {{ $labels.resolver }}";
              }
              {
                alert = "DnsResolutionErrorRatioHigh";
                expr = ''
                  (
                    sum by (resolver) (increase(blocky_error_total{job="blocky"}[15m]))
                    /
                    sum by (resolver) (increase(blocky_query_total{job="blocky"}[15m]))
                  ) > 0.01
                  and on (resolver)
                  sum by (resolver) (increase(blocky_error_total{job="blocky"}[15m])) >= 5
                  and on (resolver)
                  sum by (resolver) (increase(blocky_query_total{job="blocky"}[15m])) > 0
                '';
                for = "10m";
                labels.severity = "warning";
                annotations.summary = "Elevated Blocky resolver-chain error ratio on {{ $labels.resolver }}";
                annotations.description = "The rolling 15m Blocky resolver-chain error ratio has stayed over 1% with at least 5 estimated errors per window for 10m. This is not upstream-specific; inspect DNS probes, SERVFAIL responses, and Blocky, Unbound, and dnscrypt logs.";
              }
              {
                alert = "EndpointDown";
                expr = endpointDownExpr;
                for = "5m";
                labels.severity = "critical";
                annotations.summary = "Endpoint {{ $labels.endpoint }} is down";
                annotations.description = "Check the endpoint dashboard, DNS and publication route. For Plex, compare the direct /identity probe before investigating the backend.";
                annotations.runbook = endpointRunbook;
              }
              {
                alert = "SystemdUnitFailed";
                expr = ''(node_systemd_unit_state{${requiredNodeJobSelector},state="failed"} == 1) unless on (instance, name) ALERTS{alertname="OptedInUnitFailed",alertstate="firing"} unless on(instance,name) label_replace(games_server_enabled{job="link-node",instance="link"}, "name", "$1", "unit", "(.+)") unless on(instance,name) label_replace(games_backup_configured{job="link-node",instance="link"}, "name", "$1", "unit", "(.+)")'';
                for = "5m";
                labels.severity = "warning";
                annotations.summary = "Systemd unit {{ $labels.name }} is failed on {{ $labels.instance }}";
              }
              {
                alert = "OpenClawGatewayDown";
                expr = ''
                  max by (instance) (
                    (openclaw_gateway_active{job="link-node",instance="link"} != 1)
                    or (openclaw_gateway_healthy{job="link-node",instance="link"} != 1)
                    or (time() - openclaw_metrics_last_update_timestamp_seconds{job="link-node",instance="link"} > 180)
                    or absent(openclaw_gateway_active{job="link-node",instance="link"})
                    or absent(openclaw_gateway_healthy{job="link-node",instance="link"})
                    or absent(openclaw_metrics_last_update_timestamp_seconds{job="link-node",instance="link"})
                  ) and on (instance) (up{job="link-node",instance="link"} == 1)
                '';
                for = "5m";
                labels = {
                  severity = "critical";
                  host = "link";
                  unit = "openclaw-gateway.service";
                };
                annotations.summary = "OpenClaw gateway is down or its health telemetry is unavailable";
                annotations.description = "On link as tunnel, run journalctl --user -u openclaw-gateway.service -n 50; check http://127.0.0.1:18789/health and systemctl status openclaw-service-metrics.timer openclaw-service-metrics.service";
                annotations.runbook = "https://git.finnrut.is/tunnel/infra/src/branch/main/docs/observability-phase1.md#gateway-alert-response";
              }
              {
                alert = "RootDiskPressure";
                expr = ''node_filesystem_avail_bytes{${requiredNodeJobSelector},mountpoint="/",fstype!~"tmpfs|overlay"} / node_filesystem_size_bytes{${requiredNodeJobSelector},mountpoint="/",fstype!~"tmpfs|overlay"} < 0.15'';
                for = "10m";
                labels.severity = "warning";
                annotations.summary = "Root filesystem on {{ $labels.instance }} has less than 15% free";
              }
              {
                alert = "TelemetryStorageGrowth";
                expr = ''predict_linear(node_filesystem_avail_bytes{job="link-node",instance="link",mountpoint="/",fstype!~"tmpfs|overlay"}[6h], 7 * 24 * 3600) < 0'';
                for = "30m";
                labels.severity = "warning";
                annotations.summary = "Current filesystem growth projects Link root exhaustion within seven days";
              }
              {
                alert = "PrometheusLogicalRetentionNearLimit";
                expr = ''prometheus_tsdb_storage_blocks_bytes{instance="link"} > 1800000000'';
                for = "30m";
                labels.severity = "warning";
                annotations.summary = "Prometheus blocks exceed 1.8 GB; the 2 GB setting is logical retention, not a filesystem quota";
              }
              {
                alert = "ObservabilityTlsExpiring";
                expr = "min by (endpoint) (probe_ssl_earliest_cert_expiry{${sloProbeSelector}}) - time() < 21 * 24 * 3600";
                for = "1h";
                labels.severity = "warning";
                annotations.summary = "TLS certificate for {{ $labels.endpoint }} expires within 21 days";
              }
              {
                # Both names are kept: dashboards key on `alertname`, and the
                # internal/public split still decides who a slow endpoint is
                # visible to. Only the threshold moves out of the expression.
                # The summary must be templated now that no single sentence is
                # true of every endpoint the alert covers -- "exceeds one
                # second" was already wrong for a service held to 250ms.
                alert = "InternalSloLatencyHigh";
                expr = sloLatencyAlertExpr "internal";
                for = "30m";
                labels.severity = "warning";
                annotations.summary = "Internal endpoint {{ $labels.endpoint }} p95 latency is {{ $value | humanizeDuration }}, over its objective";
              }
              {
                alert = "PublicSloLatencyHigh";
                expr = sloLatencyAlertExpr "public";
                for = "30m";
                labels.severity = "warning";
                annotations.summary = "Public endpoint {{ $labels.endpoint }} p95 latency is {{ $value | humanizeDuration }}, over its objective";
              }
              {
                alert = "SloErrorBudgetExhausted";
                # Do not call a partial range a seven-day SLO. Requiring the
                # same live probe at the far edge of the window also prevents
                # newly added targets from exhausting their budget during
                # their first week.
                expr = sloErrorBudgetExhaustedExpr;
                for = "15m";
                labels.severity = "critical";
                annotations.summary = "{{ $labels.endpoint }} exhausted its 99% seven-day error budget";
              }
            ];
          }
        ];
      };

      dashboardDir = pkgs.linkFarm "grafana-observability-dashboards" (
        lib.mapAttrsToList (name: value: {
          inherit name;
          path = pkgs.writeText name (builtins.toJSON value);
        }) dashboards
      );

      alloyConfig = ''
        discovery.relabel "system_journal" {
          targets = []

          rule {
            source_labels = ["__journal__systemd_user_unit"]
            regex         = ".+"
            action        = "drop"
          }

          rule {
            source_labels = ["__journal__systemd_unit"]
            target_label  = "unit"
          }

          rule {
            source_labels = ["__journal__hostname"]
            target_label  = "host"
          }

          rule {
            source_labels = ["__journal_priority_keyword"]
            target_label  = "level"
          }
          ${config.infra.games.observability.journalRelabel or ""}
        }

        loki.source.journal "system" {
          max_age       = "12h"
          relabel_rules = discovery.relabel.system_journal.rules
          forward_to    = [loki.process.redact.receiver]
        }

        loki.process "redact" {
          ${config.infra.games.observability.journalStages or ""}
          stage.replace {
            expression = ${builtins.toJSON "(?i)(?:bearer\\x20+)([A-Za-z0-9._~+/-]+=*)"}
            replace    = "[REDACTED]"
          }

          stage.replace {
            expression = ${builtins.toJSON "(?i)(?:authorization|token|password|secret|api[_-]?key)(?:[\\\"'=:\\x20]+)([^,;]+)"}
            replace    = "[REDACTED]"
          }

          stage.replace {
            expression = ${builtins.toJSON "(bot[0-9]+:[A-Za-z0-9_-]+)"}
            replace    = "[REDACTED]"
          }

          forward_to = [loki.write.local.receiver]
        }

        loki.write "local" {
          endpoint {
            url = "http://${loki.backendAddress}:${toString loki.port}/loki/api/v1/push"
          }
        }
      '';

      openclawMetricsRuntimeInputs = [
        pkgs.curl
        pkgs.jq
        pkgs.coreutils
        pkgs.gawk
        pkgs.systemd
        pkgs.util-linux
      ];

      openclawMetrics = pkgs.writeShellApplication {
        name = "openclaw-service-metrics";
        runtimeInputs = openclawMetricsRuntimeInputs;
        text = ''
          metrics_dir=/var/lib/prometheus-node-exporter-text-files
          metrics_tmp="$metrics_dir/openclaw.prom.tmp"
          metrics_out="$metrics_dir/openclaw.prom"
          user_runtime=/run/user/$(id -u ${lib.escapeShellArg username})

          show_unit() {
            runuser -u ${lib.escapeShellArg username} -- env \
              XDG_RUNTIME_DIR="$user_runtime" \
              DBUS_SESSION_BUS_ADDRESS="unix:path=$user_runtime/bus" \
              systemctl --user show openclaw-gateway.service "$@" 2>/dev/null
          }

          active=0
          failed=0
          if [ "$(show_unit --property=ActiveState --value || true)" = active ]; then active=1; fi
          if [ "$(show_unit --property=ActiveState --value || true)" = failed ]; then failed=1; fi
          restarts="$(show_unit --property=NRestarts --value || true)"
          memory="$(show_unit --property=MemoryCurrent --value || true)"
          cpu_ns="$(show_unit --property=CPUUsageNSec --value || true)"

          case "$restarts" in (*[!0-9]*|"") restarts=0;; esac
          case "$memory" in (*[!0-9]*|"") memory=0;; esac
          case "$cpu_ns" in (*[!0-9]*|"") cpu_ns=0;; esac

          healthy=0
          if curl -fsS -m 5 http://127.0.0.1:18789/health | jq -e '.ok == true' >/dev/null 2>&1; then healthy=1; fi

          {
            echo '# HELP openclaw_gateway_healthy Whether the gateway HTTP health endpoint reports ok.'
            echo '# TYPE openclaw_gateway_healthy gauge'
            echo "openclaw_gateway_healthy $healthy"
            echo '# HELP openclaw_metrics_last_update_timestamp_seconds Last completed service/HTTP observation.'
            echo '# TYPE openclaw_metrics_last_update_timestamp_seconds gauge'
            echo "openclaw_metrics_last_update_timestamp_seconds $(date +%s)"
            echo '# HELP openclaw_gateway_active Whether the OpenClaw gateway user service is active.'
            echo '# TYPE openclaw_gateway_active gauge'
            echo "openclaw_gateway_active $active"
            echo '# HELP openclaw_gateway_failed Whether the OpenClaw gateway user service is failed.'
            echo '# TYPE openclaw_gateway_failed gauge'
            echo "openclaw_gateway_failed $failed"
            echo '# HELP openclaw_gateway_restarts_total Systemd restart count for the OpenClaw gateway.'
            echo '# TYPE openclaw_gateway_restarts_total counter'
            echo "openclaw_gateway_restarts_total $restarts"
            echo '# HELP openclaw_gateway_memory_bytes Current OpenClaw gateway memory use.'
            echo '# TYPE openclaw_gateway_memory_bytes gauge'
            echo "openclaw_gateway_memory_bytes $memory"
            echo '# HELP openclaw_gateway_cpu_seconds_total OpenClaw gateway CPU use.'
            echo '# TYPE openclaw_gateway_cpu_seconds_total counter'
            awk "BEGIN { print \"openclaw_gateway_cpu_seconds_total \" $cpu_ns / 1000000000 }"
          } > "$metrics_tmp"
          chmod 0644 "$metrics_tmp"
          mv "$metrics_tmp" "$metrics_out"
        '';
      };

      mcpGrafana = pkgs.writeShellApplication {
        name = "mcp-grafana-read-only";
        runtimeInputs = [ pkgs.mcp-grafana ];
        text = ''
          set -a
          # Contract: shell-compatible GRAFANA_ADMIN_PASSWORD and
          # GRAFANA_SECRET_KEY assignments. Nothing is copied to the store.
          if [ ! -r ${runtimeGrafanaSecret} ]; then
            echo "mcp-grafana is gated until ${runtimeGrafanaSecret} exists" >&2
            exit 1
          fi
          # shellcheck disable=SC1091
          source ${runtimeGrafanaSecret}
          set +a
          export GRAFANA_URL="https://${grafanaCanonical}"
          export GRAFANA_USERNAME=admin
          export GRAFANA_PASSWORD="$GRAFANA_ADMIN_PASSWORD"
          unset GRAFANA_ADMIN_PASSWORD GRAFANA_SECRET_KEY
          exec mcp-grafana \
            --disable-write \
            --enabled-tools=prometheus,loki
        '';
      };

      nginxAcl = lib.concatMapStrings (cidr: "allow ${cidr};\n") effectiveTrustedCidrs + "deny all;";
      nginxListen = [
        {
          addr = hub.homeAddress;
          port = 443;
          ssl = true;
        }
        {
          addr = hub.wireguard.ipv4Address;
          port = 443;
          ssl = true;
        }
      ];

      protectedTcpPorts = [ 53 ] ++ lib.optionals (activationReady && !localCutover) [ 443 ];
      firewallPortList = lib.concatMapStringsSep "," toString protectedTcpPorts;
      firewallLoopbackAccept = "iptables -w -A nixos-observability -i lo -s 127.0.0.0/8 -j nixos-fw-accept";
      firewallClientAccepts = lib.concatMapStringsSep "\n" (
        cidr: "iptables -w -A nixos-observability -s ${cidr} -j nixos-fw-accept"
      ) effectiveTrustedCidrs;

      mcpArgs = [
        "--disable-write"
        "--enabled-tools=prometheus,loki"
      ];
    in
    {
      assertions = [
        {
          assertion = observability.hubHost == "link" && hub.observabilityHub;
          message = "Phase 1 is Link-only and Link must be the explicit observability hub.";
        }
        {
          assertion =
            observability.trustedClientCidrs == expectedCidrs
            && (!localCutover || publicationSite.trustedClientCidrs == observability.trustedClientCidrs);
          message = "DNS, firewall, and nginx must share the active registry's exact client CIDRs.";
        }
        {
          assertion = lib.hasInfix ''
            ${firewallLoopbackAccept}
            ${firewallClientAccepts}
            iptables -w -A nixos-observability -j nixos-fw-refuse
          '' config.networking.firewall.extraCommands;
          message = "The observability firewall must accept IPv4 loopback before the exact trusted client CIDRs and refusal.";
        }
        {
          assertion = lib.all (endpoint: endpoint.backendAddress == "127.0.0.1") endpointList;
          message = "All Phase 1 application backends must be IPv4 loopback-only.";
        }
        {
          assertion =
            nodeEntries != [ ]
            && requiredNodeHostNames != [ ]
            && lib.length nodeHostNames == lib.length (lib.unique nodeHostNames);
          message = "The observability node registry must contain unique host identities and at least one required node.";
        }
        {
          assertion =
            resolverEntries != [ ]
            && lib.all (
              resolver: resolver.registryName == observability.hubHost || resolver.lan != null
            ) resolverEntries;
          message = "Every remote internal-DNS-capable host needs a LAN address for Blocky scraping.";
        }
        {
          assertion = lib.all scrapeHasSafeInstance config.services.prometheus.scrapeConfigs;
          message = "Every Prometheus scrape must expose a hostname/FQDN instance label, never a transport address.";
        }
        {
          assertion = lib.all blackboxScrapeHasDistinctTargets config.services.prometheus.scrapeConfigs;
          message = "Every Blackbox target needs a distinct label set; duplicates collapse into one series that each scrape overwrites.";
        }
        {
          assertion = lib.all blackboxScrapeModuleResolvable config.services.prometheus.scrapeConfigs;
          message = "Every Blackbox target must select a module defined in the exporter config; an unknown module fails every probe and reads as an outage.";
        }
        {
          assertion = everyProbedEndpointHasObjective;
          message = "Every probed endpoint needs an endpoint:latency_objective_seconds series; without one the latency alert's join drops it and that endpoint can never alert.";
        }
        {
          assertion = everyApplicationExcusalIsDeclared;
          message = "Every application excusedWhen signal must be declared in observability.slo.excusals.";
        }
        {
          assertion =
            observability.retention.prometheusTime == "30d"
            && observability.retention.prometheusSize == "2GB"
            && observability.retention.loki == "168h"
            && !observability.retention.hardFilesystemCaps;
          message = "Retention settings are application-level limits, not hard filesystem quotas.";
        }
        {
          assertion =
            lib.elem "--disable-write" mcpArgs && lib.elem "--enabled-tools=prometheus,loki" mcpArgs;
          message = "mcp-grafana must expose only read-only, unrestricted-scope PromQL/LogQL tools.";
        }
        {
          assertion =
            !lib.hasInfix "/home/${username}/.openclaw" alloyConfig
            && lib.hasInfix "__journal__systemd_user_unit" alloyConfig
            && lib.hasInfix ''action        = "drop"'' alloyConfig
            && lib.hasInfix ''replace    = "[REDACTED]"'' alloyConfig;
          message = "Alloy must exclude user journals and raw OpenClaw payloads; only service metrics are allowed.";
        }
        {
          assertion =
            !config.services.grafana.settings."auth.anonymous".enabled
            && !config.services.grafana.settings.users.allow_sign_up
            && !config.services.grafana.settings.auth.disable_login_form;
          message = "Grafana must use local admin auth with anonymous access and signup disabled.";
        }
        {
          assertion =
            config.systemd.services.grafana.unitConfig.ConditionPathExists == requiredRuntimeSecrets
            && (
              localCutover
              || config.systemd.services.nginx.unitConfig.ConditionPathExists == requiredRuntimeSecrets
            );
          message = "Grafana and HTTPS must remain gated on both runtime secrets.";
        }
        {
          assertion =
            config.services.prometheus.listenAddress == "127.0.0.1"
            && config.services.loki.configuration.server.http_listen_address == "127.0.0.1"
            && config.services.homepage-dashboard.openFirewall == false;
          message = "Prometheus, Loki, and Homepage must not expose their application ports.";
        }
        {
          assertion =
            lib.elem pkgs.gawk openclawMetricsRuntimeInputs
            &&
              config.systemd.services.openclaw-service-metrics.serviceConfig.ExecStart
              == lib.getExe openclawMetrics;
          message = "The OpenClaw metrics unit must execute the generated script with gawk available at runtime.";
        }
      ];

      networking.firewall = {
        extraCommands = ''
          iptables -w -N nixos-observability 2>/dev/null || iptables -w -F nixos-observability
          # Let NixOS's Podman DNS rules handle traffic to podman0's own address.
          iptables -w -A nixos-observability -p tcp --dport 53 -i podman0 -m addrtype --dst-type LOCAL --limit-iface-in -j RETURN
          iptables -w -A nixos-observability -p udp --dport 53 -i podman0 -m addrtype --dst-type LOCAL --limit-iface-in -j RETURN
          ${firewallLoopbackAccept}
          ${firewallClientAccepts}
          iptables -w -A nixos-observability -j nixos-fw-refuse
          iptables -w -I nixos-fw 1 -p tcp -m multiport --dports ${firewallPortList} -j nixos-observability
          iptables -w -I nixos-fw 1 -p udp --dport 53 -j nixos-observability
        '';
        extraStopCommands = ''
          iptables -w -D nixos-fw -p tcp -m multiport --dports ${firewallPortList} -j nixos-observability 2>/dev/null || true
          iptables -w -D nixos-fw -p udp --dport 53 -j nixos-observability 2>/dev/null || true
          iptables -w -F nixos-observability 2>/dev/null || true
          iptables -w -X nixos-observability 2>/dev/null || true
        '';
      };

      age.secrets = lib.mkMerge [
        (lib.mkIf hasCloudflareSecret {
          "cloudflare-acme-dns01" = {
            file = cloudflareSecret;
            owner = "root";
            group = "root";
            mode = "0400";
          };
        })
        (lib.mkIf hasGrafanaSecret {
          "grafana-admin" = {
            file = grafanaSecret;
            owner = username;
            group = "users";
            mode = "0400";
          };
        })
      ];

      security.acme = lib.mkIf (!localCutover) {
        acceptTerms = true;
        defaults.email = email;
        certs."grafana.home.finnrut.is" = {
          domain = "grafana.home.finnrut.is";
          extraDomainNames = [ "homepage.home.finnrut.is" ];
          dnsProvider = "cloudflare";
          environmentFile = runtimeCloudflareSecret;
          group = "nginx";
        };
      };

      services.nginx = lib.mkIf (!localCutover) {
        enable = true;
        recommendedGzipSettings = true;
        recommendedOptimisation = true;
        recommendedProxySettings = true;
        recommendedTlsSettings = true;
        virtualHosts = {
          "grafana.home.finnrut.is" = {
            listen = nginxListen;
            onlySSL = true;
            useACMEHost = "grafana.home.finnrut.is";
            locations."/" = {
              proxyPass = "http://${grafana.backendAddress}:${toString grafana.port}";
              proxyWebsockets = true;
              extraConfig = nginxAcl;
            };
          };
          "homepage.home.finnrut.is" = {
            listen = nginxListen;
            onlySSL = true;
            useACMEHost = "grafana.home.finnrut.is";
            locations."/" = {
              proxyPass = "http://${homepage.backendAddress}:${toString homepage.port}";
              proxyWebsockets = true;
              extraConfig = nginxAcl;
            };
          };
        };
      };

      services.grafana = {
        enable = true;
        openFirewall = false;
        settings = {
          server = {
            http_addr = if localCutover then grafanaBindAddress else grafana.backendAddress;
            http_port = grafana.port;
            domain = if localCutover then grafanaCanonical else grafana.dnsName;
            root_url = "https://${if localCutover then grafanaCanonical else grafana.dnsName}/";
            enforce_domain = true;
          };
          analytics = {
            reporting_enabled = false;
            check_for_updates = false;
          };
          # Land on the overview instead of Grafana's stock welcome page.
          dashboards.default_home_dashboard_path = "${dashboardDir}/home.json";
          security = {
            admin_user = "admin";
            admin_password = "$__env{GRAFANA_ADMIN_PASSWORD}";
            secret_key = "$__env{GRAFANA_SECRET_KEY}";
            disable_gravatar = true;
            cookie_secure = true;
          };
          users = {
            allow_sign_up = false;
            allow_org_create = false;
          };
          "auth.anonymous".enabled = false;
          auth.disable_login_form = false;
        };
        provision = {
          enable = true;
          datasources.settings = {
            apiVersion = 1;
            prune = true;
            datasources = [
              {
                name = "Prometheus";
                uid = "prometheus";
                type = "prometheus";
                access = "proxy";
                url = "http://${prometheus.backendAddress}:${toString prometheus.port}";
                jsonData = {
                  # Every scrape job in this deployment runs at 60s. Without
                  # this key Grafana assumes 15s, `$__rate_interval` resolves
                  # to 1m, and `rate(x[1m])` over 60s-scraped data has fewer
                  # than two samples per window and returns *zero series* --
                  # the panel reads "No data" with no error anywhere. With it,
                  # `$__rate_interval` = max($__interval + 1m, 4 x 1m), i.e.
                  # never below 4m, which is four samples per window and
                  # survives a missed scrape.
                  timeInterval = "60s";
                  # POST keeps the long `label_replace(...)` expressions on
                  # the DNS dashboard off the URL line.
                  httpMethod = "POST";
                  # Lets Grafana enable the PromQL features this server
                  # actually has rather than probing for them on every
                  # dashboard load.
                  prometheusType = "Prometheus";
                  prometheusVersion = "3.14.0";
                  # Generated dashboards ship raw PromQL; never bounce the
                  # panel editor into the visual builder, which cannot
                  # round-trip these expressions.
                  defaultEditor = "code";
                };
                isDefault = true;
                editable = false;
              }
              {
                name = "Loki";
                uid = "loki";
                type = "loki";
                access = "proxy";
                url = "http://${loki.backendAddress}:${toString loki.port}";
                # The default is 1000, which truncates the blocklist-refresh
                # audit panel on any window wider than a few hours. There is
                # deliberately no `timeInterval` here: LogQL step selection
                # comes from the panel, so the Prometheus rate-interval bug
                # has no Loki equivalent.
                jsonData.maxLines = 5000;
                editable = false;
              }
            ];
          };
          dashboards.settings = {
            apiVersion = 1;
            providers = [
              {
                name = "Phase 1 observability";
                type = "file";
                disableDeletion = true;
                allowUiUpdates = false;
                updateIntervalSeconds = 60;
                options.path = dashboardDir;
              }
            ];
          };
          alerting.contactPoints.settings = {
            apiVersion = 1;
            # Provisioning must delete the persisted receiver, not merely stop
            # declaring it. Prometheus notifications now belong to Alertmanager.
            deleteContactPoints = [
              {
                orgId = 1;
                uid = "telegram-disabled-review";
              }
            ];
          };
        };
      };

      systemd.services.grafana.serviceConfig.EnvironmentFile = [
        runtimeGrafanaSecret
      ];

      services.prometheus = {
        enable = true;
        listenAddress = prometheus.backendAddress;
        inherit (prometheus) port;
        retentionTime = observability.retention.prometheusTime;
        extraFlags = [ "--storage.tsdb.retention.size=${observability.retention.prometheusSize}" ];
        ruleFiles = [ recordingAndAlertRules ];
        scrapeConfigs =
          nodeScrapeConfigs
          ++ [
            {
              job_name = "prometheus";
              static_configs = [
                {
                  targets = [ "${prometheus.backendAddress}:${toString prometheus.port}" ];
                  labels.instance = "link";
                }
              ];
            }
            {
              job_name = "alertmanager";
              static_configs = [
                {
                  targets = [
                    "${config.services.prometheus.alertmanager.listenAddress}:${toString config.services.prometheus.alertmanager.port}"
                  ];
                  labels.instance = "link";
                }
              ];
            }
            {
              job_name = "loki";
              static_configs = [
                {
                  targets = [ "${loki.backendAddress}:${toString loki.port}" ];
                  labels.instance = "link";
                }
              ];
            }
            {
              job_name = "alloy";
              static_configs = [
                {
                  targets = [ "${alloy.backendAddress}:${toString alloy.port}" ];
                  labels.instance = "link";
                }
              ];
            }
            {
              job_name = "blackbox";
              static_configs = [
                {
                  targets = [ "${blackbox.backendAddress}:${toString blackbox.port}" ];
                  labels.instance = "link";
                }
              ];
            }
            {
              job_name = "blocky";
              static_configs = blockyScrapeTargets;
            }
            {
              job_name = "dnscrypt-proxy";
              scrape_interval = "60s";
              metrics_path = "/metrics";
              static_configs = dnscryptScrapeTargets;
            }
            {
              job_name = "unbound";
              scrape_interval = "60s";
              metrics_path = "/metrics";
              static_configs = unboundScrapeTargets;
            }
            (mkBlackboxScrape {
              name = "dns";
              module = "dns";
              instanceLabel = "resolver";
              targets = map (resolver: {
                targets = [ "${hostRegistry.${resolver}.homeAddress}:53" ];
                labels = { inherit resolver; };
              }) publicationSite.internalDnsHosts;
            })
            (mkBlackboxScrape {
              name = "dns-checks";
              moduleLabel = "__probe_module";
              exporterLabel = "__blackbox_exporter";
              instanceLabel = "instance";
              scrapeInterval = "60s";
              # Leave enough room for Blackbox's 5s probe timeout while still
              # bounding an unavailable remote exporter promptly.
              scrapeTimeout = "10s";
              targets = dnsCheckTargets;
            })
            (mkBlackboxScrape {
              name = "internal";
              module = internalProbeModule;
              moduleLabel = internalProbeModuleLabel;
              targets = internalProbes;
            })
          ]
          ++ lib.optional (!localCutover) (mkBlackboxScrape {
            name = "private";
            module = "https_internal";
            targets = privateProbes;
          });
        exporters = {
          node = {
            enable = true;
            listenAddress = node.backendAddress;
            inherit (node) port;
            enabledCollectors = [ "systemd" ];
            extraFlags = [ "--collector.textfile.directory=/var/lib/prometheus-node-exporter-text-files" ];
          };
          blackbox = {
            enable = true;
            listenAddress = blackbox.backendAddress;
            inherit (blackbox) port;
            configFile = blackboxConfig;
          };
        };
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/prometheus-node-exporter-text-files 0755 root root - -"
      ];

      systemd.services.openclaw-service-metrics = {
        description = "Export health/resource telemetry for the OpenClaw gateway without payloads";
        serviceConfig = {
          Type = "oneshot";
          Slice = "batch-metrics.slice";
          OOMScoreAdjust = 700;
          ExecStart = lib.getExe openclawMetrics;
          NoNewPrivileges = true;
          PrivateTmp = true;
          # `true` also masks /run/user, which hides the user bus that the
          # `systemctl --user` probe needs: every metric then reads 0 and
          # OpenClawGatewayDown fires while the gateway is running fine.
          ProtectHome = "read-only";
          ProtectSystem = "strict";
          ReadWritePaths = [ "/var/lib/prometheus-node-exporter-text-files" ];
        };
      };

      systemd.timers.openclaw-service-metrics = {
        description = "Refresh OpenClaw service-only Prometheus metrics";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2m";
          OnUnitActiveSec = "1m";
          Unit = "openclaw-service-metrics.service";
        };
      };

      services.loki = {
        enable = true;
        configuration = {
          auth_enabled = false;
          server = {
            http_listen_address = loki.backendAddress;
            http_listen_port = loki.port;
            grpc_listen_address = loki.backendAddress;
          };
          common = {
            path_prefix = "/var/lib/loki";
            replication_factor = 1;
            # Loki advertises itself to its own components by auto-detecting
            # the host's primary interface, so it registered as
            # 192.168.6.6:9095 while `grpc_listen_address` above binds
            # loopback only. The distributor then dialled an address nothing
            # was listening on: every push failed with a 500 and the whole
            # journal was silently discarded. `common.instance_addr` covers
            # the query frontend as well as the ring -- pinning the ring alone
            # fixes writes but leaves reads broken.
            instance_addr = loki.backendAddress;
            ring = {
              kvstore.store = "inmemory";
              instance_addr = loki.backendAddress;
            };
          };
          schema_config.configs = [
            {
              from = "2024-01-01";
              store = "tsdb";
              object_store = "filesystem";
              schema = "v13";
              index = {
                prefix = "index_";
                period = "24h";
              };
            }
          ];
          storage_config.filesystem.directory = "/var/lib/loki/chunks";
          compactor = {
            working_directory = "/var/lib/loki/compactor";
            retention_enabled = true;
            delete_request_store = "filesystem";
          };
          limits_config = {
            retention_period = observability.retention.loki;
            allow_structured_metadata = true;
          };
        };
      };

      services.alloy = {
        enable = true;
        configPath = "/etc/alloy/config.alloy";
        extraFlags = [
          "--server.http.listen-addr=${alloy.backendAddress}:${toString alloy.port}"
          "--disable-reporting"
        ];
      };
      environment.etc."alloy/config.alloy" = {
        text = alloyConfig;
        mode = "0444";
      };

      services.homepage-dashboard = {
        enable = true;
        openFirewall = false;
        listenPort = homepage.port;
        allowedHosts = lib.concatStringsSep "," [
          (if localCutover then homepageCanonical else homepage.dnsName)
          "${if localCutover then homepageCanonical else homepage.dnsName}:443"
          "localhost:${toString homepage.port}"
          "127.0.0.1:${toString homepage.port}"
        ];
        settings = {
          title = "Link observability";
          headerStyle = "clean";
          statusStyle = "dot";
          hideVersion = true;
          # "stone" is Tailwind's warmest neutral, so the handful of surfaces
          # homepage-theme.css does not reach still land in the blog's family
          # rather than reverting to a cold slate.
          color = "stone";
        };
        # Restyled to match blog.finnrut.is; see the file header for how.
        customCSS =
          builtins.readFile ./homepage-theme-tokens.css + "\n" + builtins.readFile ./homepage-theme.css;
        services =
          if localCutover then
            homepageServiceGroups
          else
            [
              {
                Observability =
                  map
                    (endpoint: {
                      "${endpoint.description}" = {
                        href = "https://${endpoint.dnsName}";
                        inherit (endpoint) description;
                      };
                    })
                    (
                      builtins.filter (
                        endpoint: endpoint.homepage && endpoint.dnsName != homepage.dnsName
                      ) privateEndpoints
                    );
              }
            ];
        widgets = [
          {
            resources = {
              cpu = true;
              memory = true;
              disk = "/";
            };
          }
        ];
      };
      systemd.services.homepage-dashboard.environment.HOSTNAME =
        if localCutover then homepageBindAddress else homepage.backendAddress;

      home-manager.users.${username} = {
        home.packages = [ mcpGrafana ];
        mcp-servers.settings.servers.grafana-local = {
          command = lib.getExe mcpGrafana;
          args = [ ];
        };
      };

      # Generated configuration stays in the closure and is evaluated before
      # secrets exist, but runtime activation is an AND gate on both agenix
      # paths. No unit below can start early.
      systemd.services."acme-grafana.home.finnrut.is".unitConfig.ConditionPathExists = lib.mkIf (
        !localCutover
      ) requiredRuntimeSecrets;
      systemd.services.alloy.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.grafana.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.homepage-dashboard.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.loki.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.nginx.unitConfig.ConditionPathExists = lib.mkIf (
        !localCutover
      ) requiredRuntimeSecrets;
      systemd.services.openclaw-service-metrics.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.prometheus.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
      systemd.services.prometheus-blackbox-exporter.unitConfig.ConditionPathExists =
        requiredRuntimeSecrets;
      systemd.services.prometheus-node-exporter.unitConfig.ConditionPathExists = requiredRuntimeSecrets;
    };
}
