# Structural validation for the Nix-generated Grafana dashboards.
#
# The dashboards used to be opaque `builtins.toJSON` blobs built inside a NixOS
# module, so nothing could look at them without building a system. They are now
# exposed as `flake.grafanaDashboards`, and this check asserts the properties
# that were silently violated before: panels without units rendering raw
# numbers, `stat` panels pointed at many-series booleans rendering a wall of
# 1's, and hand-written grid coordinates overlapping.
{ lib, config, ... }:
let
  dashboards = config.flake.grafanaDashboards;
  viz = import ../../lib/grafana.nix { inherit lib; };

  # Unit ids as spelled in grafana-data's `valueFormats/categories.ts`.
  knownUnits = [
    "none"
    "short"
    "sishort"
    "locale"
    "percent"
    "percentunit"
    "bytes"
    "decbytes"
    "Bps"
    "binBps"
    "bps"
    "Kbits"
    "Mbits"
    "pps"
    "s"
    "ms"
    "ns"
    "d"
    "dtdurations"
    "dtdurationms"
    "dthms"
    "dtdhms"
    "ops"
    "reqps"
    "iops"
    "hertz"
    "celsius"
    "dateTimeAsIso"
  ];

  # Panel types that display a number and therefore must name a unit.
  numericPanelTypes = [
    "stat"
    "gauge"
    "bargauge"
    "timeseries"
    "barchart"
    "piechart"
  ];

  # A `stat` reduces every series to one big number. Above this many series it
  # stops being a summary and becomes an unreadable grid, which is exactly the
  # failure mode this work set out to remove: point those at a table, a
  # state-timeline or a bargauge instead.
  statMultiSeriesAllowance = 4;

  # Panel types fed a Prometheus classic histogram straight into a cell grid.
  # Getting that shape wrong renders without erroring, so the shape is
  # asserted here instead.
  histogramPanelTypes = [ "heatmap" ];

  # Grafana's numeric rows-frame conversion treats classic histogram upper
  # bounds as lower bounds, shifting every `le` bucket upward.
  numericHeatmapScales = [
    "linear"
    "log"
    "symlog"
  ];

  # A rate/increase window narrower than 4x the scrape interval has fewer than
  # four samples, and at exactly 1x returns *zero series*: the panel reads "No
  # data" and nothing errors. Everything here is scraped at 60s, so any
  # literal window below 4m is a bug. This is the rule that would have caught
  # the entire "No data" class the DNS dashboard rebuild started from.
  minimumRateWindowSeconds = 240;
in
{
  perSystem =
    { pkgs, ... }:
    let
      # These land in the store as files rather than environment variables:
      # the serialised dashboards are well past the size a builder's
      # environment can carry.
      dashboardsFile = pkgs.writeText "grafana-dashboards.json" (builtins.toJSON dashboards);
      configFile = pkgs.writeText "grafana-dashboard-check-config.json" (
        builtins.toJSON {
          inherit knownUnits;
          inherit numericPanelTypes;
          inherit statMultiSeriesAllowance;
          inherit histogramPanelTypes;
          inherit numericHeatmapScales;
          inherit minimumRateWindowSeconds;
          linkCacheEnabled = config.linkCache.enable;
          targetlessPanelTypes = viz.targetlessTypes;
        }
      );
      validator = pkgs.writeText "validate-grafana-dashboards.py" ''
        import copy, json, re, sys

        dashboards = json.load(open(sys.argv[1]))
        config = json.load(open(sys.argv[2]))
        known_units = set(config["knownUnits"])
        numeric_types = set(config["numericPanelTypes"])
        stat_allowance = config["statMultiSeriesAllowance"]
        targetless_types = set(config["targetlessPanelTypes"])
        histogram_types = set(config["histogramPanelTypes"])
        numeric_heatmap_scales = set(config["numericHeatmapScales"])
        min_rate_window = config["minimumRateWindowSeconds"]

        # PromQL duration suffixes, in seconds.
        RANGE_UNITS = {
            "ms": 0.001,
            "s": 1,
            "m": 60,
            "h": 3600,
            "d": 86400,
            "w": 604800,
            "y": 31536000,
        }
        problems = []


        def fail(dashboard, message):
            problems.append(f"{dashboard}: {message}")


        # These four panels share one evaluator-state contract. Keep it local to
        # the alerts dashboard: generic title/description scanning would make
        # unrelated dashboard wording part of this structural check.
        def alert_duration_contract_problems(dashboard):
            required_titles = [
                "Longest evaluator age",
                "Firing alerts (evaluator age)",
                "Alert evaluator state over time",
                "Evaluator timestamp changes",
            ]
            errors = []
            by_title = {}
            panels = dashboard.get("panels", [])
            for title in required_titles:
                matches = [panel for panel in panels if panel.get("title") == title]
                if len(matches) != 1:
                    errors.append(f"expected exactly one {title!r} panel, found {len(matches)}")
                else:
                    by_title[title] = matches[0]

            table = by_title.get("Firing alerts (evaluator age)")
            if table is not None:
                targets = table.get("targets", [])
                if len(targets) != 1 or not targets[0].get("instant") or targets[0].get("format") != "table":
                    errors.append("firing evaluator-age table target must remain instant/table")
                organize = next(
                    (item for item in table.get("transformations", []) if item.get("id") == "organize"),
                    None,
                )
                if organize is None or organize.get("options", {}).get("renameByName", {}).get("Value") != "Evaluator age":
                    errors.append("firing evaluator-age table must rename Value to 'Evaluator age'")
                sort = next(
                    (item for item in table.get("transformations", []) if item.get("id") == "sortBy"),
                    None,
                )
                sort_fields = sort.get("options", {}).get("sort", []) if sort else []
                if len(sort_fields) != 1 or sort_fields[0].get("field") != "Evaluator age" or sort_fields[0].get("desc") is not True:
                    errors.append("firing evaluator-age table must sort descending by 'Evaluator age'")
                overrides = [
                    override
                    for override in table.get("fieldConfig", {}).get("overrides", [])
                    if override.get("matcher", {}).get("id") == "byName"
                    and override.get("matcher", {}).get("options") == "Evaluator age"
                ]
                if len(overrides) != 1 or not any(
                    prop.get("id") == "unit" and prop.get("value") == "dtdurations"
                    for prop in overrides[0].get("properties", [])
                ):
                    errors.append("firing evaluator-age table needs one duration override for 'Evaluator age'")

            timeline = by_title.get("Alert evaluator state over time")
            if timeline is not None:
                if timeline.get("fieldConfig", {}).get("defaults", {}).get("noValue") != "No evaluator sample":
                    errors.append("evaluator timeline noValue must be 'No evaluator sample'")
                if timeline.get("options", {}).get("connectNulls") is not False:
                    errors.append("evaluator timeline gaps must not be connected")
            return errors


        # DNS has one canonical private-record probe and a separate diagnostic
        # job. These assertions keep their selectors and the pinned metric
        # names visible without attempting to interpret dashboard layout.
        def dns_contract_problems(dashboard):
            required = {
                "Resolver exporter reachability": [
                    'up{job=~"blocky|dnscrypt-proxy|unbound",resolver=~"$resolver"}',
                ],
                "Unbound statistics collection": [
                    'unbound_up{job="unbound",resolver=~"$resolver"}',
                ],
                "Resolver systemd units": [
                    "node_systemd_unit_state{",
                    'name=~"blocky.service|dnscrypt-proxy.service|unbound.service"',
                    'state="active"',
                ],
                "Diagnostic DNS assertions": [
                    'probe_success{job="blackbox-dns-checks",resolver=~"$resolver"}',
                    "{{resolver}} · {{layer}} · {{vantage}} · {{transport}}",
                ],
                "Diagnostic probe reachability": [
                    'up{job="blackbox-dns-checks",resolver=~"$resolver"}',
                    "{{resolver}} · {{layer}} · {{vantage}} · {{transport}}",
                ],
                "DNSCrypt workload": [
                    'dnscrypt_proxy_queries_total{job="dnscrypt-proxy",resolver=~"$resolver"}',
                ],
                "DNSCrypt cache activity": [
                    'dnscrypt_proxy_cache_hits_total{job="dnscrypt-proxy",resolver=~"$resolver"}',
                    'dnscrypt_proxy_cache_misses_total{job="dnscrypt-proxy",resolver=~"$resolver"}',
                ],
                "DNSCrypt server response time": [
                    'dnscrypt_proxy_server_response_time_average_ms{job="dnscrypt-proxy",resolver=~"$resolver"}',
                ],
                "Unbound workload": [
                    'unbound_queries_total{job="unbound",resolver=~"$resolver"}',
                ],
                "Unbound cache and prefetch": [
                    'unbound_cache_hits_total{job="unbound",resolver=~"$resolver"}',
                    'unbound_cache_misses_total{job="unbound",resolver=~"$resolver"}',
                    'unbound_prefetches_total{job="unbound",resolver=~"$resolver"}',
                ],
                "Unbound request-list pressure": [
                    'unbound_request_list_current_all{job="unbound",resolver=~"$resolver"}',
                    'unbound_request_list_current_user{job="unbound",resolver=~"$resolver"}',
                    'unbound_request_list_current_replies{job="unbound",resolver=~"$resolver"}',
                ],
                "Unbound recursive timing": [
                    'unbound_recursion_time_seconds_avg{job="unbound",resolver=~"$resolver"}',
                ],
            }
            errors = []
            panels = dashboard.get("panels", [])
            for title, fragments in required.items():
                matches = [panel for panel in panels if panel.get("title") == title]
                if len(matches) != 1:
                    errors.append(f"expected exactly one {title!r} panel, found {len(matches)}")
                    continue
                text = "\n".join(
                    target.get("expr", "") + "\n" + target.get("legendFormat", "")
                    for target in matches[0].get("targets", [])
                )
                for fragment in fragments:
                    if fragment not in text:
                        errors.append(f"{title}: missing required selector/identity {fragment!r}")

            canonical = [panel for panel in panels if panel.get("title") == "External view (blackbox probe)"]
            if len(canonical) != 1:
                errors.append(f"expected exactly one canonical DNS probe panel, found {len(canonical)}")
            else:
                canonical_text = "\n".join(target.get("expr", "") for target in canonical[0].get("targets", []))
                if 'job="blackbox-dns"' not in canonical_text or "blackbox-dns-checks" in canonical_text:
                    errors.append("canonical DNS probe panel must select only job=blackbox-dns")

            text = json.dumps(dashboard)
            for forbidden in (
                "dnscrypt_proxy_blocked_queries_total",
                "dnscrypt_proxy_query_log_entries",
                "dnscrypt_proxy_memory_usage_bytes",
            ):
                if forbidden in text:
                    errors.append(f"forbidden DNSCrypt blocked/log metric claim {forbidden!r}")
            return errors


        def endpoint_probe_contract_problems(dashboard):
            errors = []
            for panel in dashboard.get("panels", []):
                if dashboard.get("uid") == "media-health" and panel.get("title") == "Plex direct vs published":
                    continue
                for target in panel.get("targets", []):
                    for selector in re.findall(r"\bprobe_[a-z_]+\{([^{}]*)\}", target.get("expr", "")):
                        if re.search(r"\bendpoint\s*(?:=|!=|=~|!~)", selector) and not re.search(
                            r'\bjob(?:=|=~)"(?:blackbox-internal|blackbox-private|blackbox-internal\|blackbox-private)"', selector
                        ):
                            errors.append(f"{panel.get('title')}: endpoint aggregate must exclude diagnostic probe jobs")
            return errors


        # Iterating registered dashboards alone cannot detect a dropped import.
        if ("nix-cache.json" in dashboards) != config["linkCacheEnabled"]:
            fail("nix-cache.json", "dashboard must be registered exactly when Link cache is enabled")

        for name, dashboard in sorted(dashboards.items()):
            # 42 is the final v1 dashboard schema. Emitting anything lower
            # makes Grafana rewrite datasource refs and panel fields on load.
            if dashboard.get("schemaVersion") != 42:
                fail(name, "schemaVersion must be 42")
            if not dashboard.get("uid"):
                fail(name, "missing uid")

            seen_ids = set()
            occupied = {}

            for panel in dashboard.get("panels", []):
                title = panel.get("title", "<untitled>")
                ptype = panel.get("type")

                panel_id = panel.get("id")
                if panel_id in seen_ids:
                    fail(name, f"{title}: duplicate panel id {panel_id}")
                seen_ids.add(panel_id)

                grid = panel.get("gridPos")
                if not grid:
                    fail(name, f"{title}: missing gridPos")
                    continue
                if grid["x"] + grid["w"] > 24:
                    fail(name, f"{title}: overflows the 24-column grid")
                # Report one line per panel, not one per overlapping cell.
                collision = None
                for y in range(grid["y"], grid["y"] + grid["h"]):
                    row = occupied.setdefault(y, set())
                    for x in range(grid["x"], grid["x"] + grid["w"]):
                        if x in row and collision is None:
                            collision = (x, y)
                        row.add(x)
                if collision is not None:
                    fail(name, f"{title}: overlaps another panel at {collision}")

                if ptype == "row":
                    # An expanded row keeps its children as siblings; filling
                    # both places duplicates or hides panels.
                    if panel.get("collapsed") is not False or panel.get("panels") != []:
                        fail(name, f"{title}: expanded rows need collapsed=false and panels=[]")
                    continue

                defaults = panel.get("fieldConfig", {}).get("defaults", {})
                unit = defaults.get("unit")
                if ptype in targetless_types:
                    continue
                if ptype in numeric_types and unit is None:
                    fail(name, f"{title}: {ptype} panel declares no unit")
                if unit is not None and unit not in known_units:
                    fail(name, f"{title}: unknown unit {unit!r}")

                thresholds = defaults.get("thresholds")
                if thresholds:
                    steps = thresholds.get("steps", [])
                    if not steps:
                        fail(name, f"{title}: thresholds with no steps")
                    elif steps[0].get("value") is not None:
                        fail(name, f"{title}: base threshold step must have value null")

                targets = panel.get("targets", [])
                if not targets and ptype not in targetless_types:
                    fail(name, f"{title}: no targets")

                # The alertlist panel filters rules by datasource *display
                # name*, not uid, so a uid here silently renders nothing.
                if ptype == "alertlist":
                    ds = panel.get("options", {}).get("datasource")
                    if ds is not None and ds.islower() and " " not in ds:
                        fail(
                            name,
                            f"{title}: alertlist options.datasource must be the datasource "
                            f"display name, not the uid {ds!r}",
                        )
                for target in targets:
                    if not target.get("expr", "").strip():
                        fail(name, f"{title}: target with empty expr")
                    # Leaving these implicit makes behaviour depend on which
                    # Grafana version renders the dashboard.
                    if "instant" not in target or "range" not in target:
                        fail(name, f"{title}: target must set instant and range")
                    if target.get("instant") and target.get("range"):
                        fail(name, f"{title}: target cannot be both instant and range")

                    # The bug this rule exists for: `rate(x[1m])` over
                    # 60s-scraped data has one sample per window and returns
                    # ZERO series. The panel says "No data" and nothing
                    # errors. Only `$__rate_interval` (>= 4m once the
                    # datasource declares timeInterval), `$__range`, `$__auto`
                    # or an explicit window of at least 4m is safe.
                    expr = target.get("expr", "")
                    if re.search(r"\b(rate|irate|increase|delta|idelta)\s*\(", expr):
                        # Strip string literals first. A label matcher like
                        # `device=~"[a-z]+[0-9]+"` contains brackets that are
                        # character classes, not range windows; a range
                        # window never appears inside a quoted string.
                        bare = re.sub(r"\"[^\"]*\"|'[^']*'", '""', expr)
                        for window in re.findall(r"\[([^\]]*)\]", bare):
                            # Subquery `[10m:1m]`: the range is the first half.
                            window = window.split(":")[0].strip()
                            if not window or window.startswith("$"):
                                continue
                            match = re.fullmatch(r"(\d+)(ms|s|m|h|d|w|y)", window)
                            if not match:
                                fail(name, f"{title}: unparseable range window [{window}]")
                                continue
                            seconds = int(match.group(1)) * RANGE_UNITS[match.group(2)]
                            if seconds < min_rate_window:
                                fail(
                                    name,
                                    f"{title}: rate window [{window}] is below "
                                    f"{min_rate_window}s; at a 60s scrape this "
                                    "returns no series at all",
                                )

                if ptype == "stat":
                    reduce = panel.get("options", {}).get("reduceOptions")
                    if not reduce or not reduce.get("calcs"):
                        fail(name, f"{title}: stat panel needs reduceOptions.calcs")
                    # Several targets in one stat means several big numbers;
                    # without value_and_name none of them is labelled.
                    if len(targets) > stat_allowance and panel.get("options", {}).get(
                        "textMode"
                    ) not in ("value_and_name", "name"):
                        fail(
                            name,
                            f"{title}: stat with {len(targets)} targets must use "
                            "textMode value_and_name so the tiles are labelled",
                        )

                # A heatmap fed a classic histogram can fail silently in several
                # ways. Assert the configuration contracts visible in the JSON.
                if ptype in histogram_types:
                    options = panel.get("options", {})
                    if options.get("calculate") is not False:
                        fail(
                            name,
                            f"{title}: heatmap must set options.calculate=false "
                            "or it re-bins already-bucketed data",
                        )
                    if not options.get("yAxis", {}).get("unit"):
                        fail(
                            name,
                            f"{title}: heatmap needs options.yAxis.unit; the y "
                            "field's own unit is forced to 'short'",
                        )
                    rows_frame = options.get("rowsFrame", {})
                    scale_type = rows_frame.get("yBucketScale", {}).get("type")
                    if rows_frame.get("layout") == "le" and scale_type in numeric_heatmap_scales:
                        fail(
                            name,
                            f"{title}: classic `le` heatmap must not set numeric "
                            f"rowsFrame.yBucketScale {scale_type!r}; Grafana shifts "
                            "bucket bounds upward",
                        )
                    for target in targets:
                        if target.get("format") != "heatmap":
                            fail(
                                name,
                                f"{title}: heatmap target must set format='heatmap' "
                                "or the datasource never de-accumulates the buckets",
                            )
                        legend = target.get("legendFormat")
                        if legend not in (None, "{{le}}"):
                            fail(
                                name,
                                f"{title}: heatmap legendFormat must be "
                                f"'{{{{le}}}}', not {legend!r}",
                            )
                        # More than one non-`le` dimension emits several
                        # heatmap-rows frames and the panel keeps only the
                        # last, dropping the rest with no warning.
                        for by in re.findall(r"\bby\s*\(([^)]*)\)", target.get("expr", "")):
                            labels = [lab.strip() for lab in by.split(",") if lab.strip()]
                            if "le" in labels and labels != ["le"]:
                                fail(
                                    name,
                                    f"{title}: heatmap target aggregates by "
                                    f"({by.strip()}); only `by (le)` renders -- "
                                    "extra dimensions silently drop frames",
                                )

                if ptype in ("state-timeline", "status-history"):
                    if not defaults.get("mappings") and not thresholds:
                        fail(name, f"{title}: {ptype} needs mappings or thresholds to colour states")

            for message in endpoint_probe_contract_problems(dashboard):
                fail(name, message)
            if name == "alerts.json":
                for message in alert_duration_contract_problems(dashboard):
                    fail(name, message)
            if name == "dns.json":
                for message in dns_contract_problems(dashboard):
                    fail(name, message)

        if "alerts.json" not in dashboards:
            fail("alerts.json", "missing alerts dashboard")
        else:
            # Regression fixtures mutate in-memory copies only. They prove this
            # narrow contract rejects the former sort label and timeline text.
            alerts = dashboards["alerts.json"]
            delivery_panels = [
                panel for panel in alerts["panels"]
                if panel.get("title") == "Alertmanager notification attempts / failures"
            ]
            if len(delivery_panels) != 1:
                fail("alerts.json", "expected one Alertmanager delivery panel")
            else:
                targets = delivery_panels[0].get("targets", [])
                expected = {
                    "{{integration}} attempts": "alertmanager_notifications_total",
                    "{{integration}} failures": "alertmanager_notifications_failed_total",
                }
                if len(targets) != 2 or {t.get("legendFormat") for t in targets} != set(expected):
                    fail("alerts.json", "delivery panel needs named attempts/failures per integration")
                for target in targets:
                    expression = target.get("expr", "")
                    metric = expected.get(target.get("legendFormat"), "missing")
                    if expression != 'sum by (integration) (increase(' + metric + '{job="alertmanager"}[1h]))':
                        fail("alerts.json", "delivery panel must aggregate the loopback job without zero fallback")
            old_sort = copy.deepcopy(alerts)
            old_sort_table = next(
                panel for panel in old_sort["panels"]
                if panel.get("title") == "Firing alerts (evaluator age)"
            )
            old_sort_transform = next(
                item for item in old_sort_table["transformations"] if item.get("id") == "sortBy"
            )
            old_sort_transform["options"]["sort"][0]["field"] = "Active for"
            if not alert_duration_contract_problems(old_sort):
                fail("alerts.json", "fixture with old 'Active for' sort unexpectedly passed")

            old_timeline = copy.deepcopy(alerts)
            old_timeline_panel = next(
                panel for panel in old_timeline["panels"]
                if panel.get("title") == "Alert evaluator state over time"
            )
            old_timeline_panel["fieldConfig"]["defaults"]["noValue"] = "OK"
            if not alert_duration_contract_problems(old_timeline):
                fail("alerts.json", "fixture with old timeline 'OK' unexpectedly passed")

        if "dns.json" not in dashboards:
            fail("dns.json", "missing DNS dashboard")
        else:
            old_dns = copy.deepcopy(dashboards["dns.json"])
            old_diagnostic = next(
                panel for panel in old_dns["panels"]
                if panel.get("title") == "Diagnostic DNS assertions"
            )
            old_diagnostic["targets"][0]["expr"] = old_diagnostic["targets"][0]["expr"].replace(
                "blackbox-dns-checks", "blackbox-dns"
            )
            if not dns_contract_problems(old_dns):
                fail("dns.json", "fixture with canonical diagnostic job unexpectedly passed")

        for metric in ["probe_success", "probe_duration_seconds", "probe_http_status_code"]:
            unsafe_endpoint = {
                "panels": [{"title": "Endpoints", "targets": [{"expr": f'{metric}{{endpoint!=""}}'}]}]
            }
            if not endpoint_probe_contract_problems(unsafe_endpoint):
                fail("validator-self-test", f"broad {metric} selector should include diagnostics and fail")

        if problems:
            print("Grafana dashboard validation failed:", file=sys.stderr)
            for problem in problems:
                print(f"  - {problem}", file=sys.stderr)
            sys.exit(1)

        total = sum(len(d.get("panels", [])) for d in dashboards.values())
        print(f"validated {len(dashboards)} dashboards, {total} panels")
      '';
    in
    {
      checks.grafana-dashboards =
        pkgs.runCommand "grafana-dashboards-check" { nativeBuildInputs = [ pkgs.python3 ]; }
          ''
            python3 ${validator} ${dashboardsFile} ${configFile}
            touch "$out"
          '';
    };
}
