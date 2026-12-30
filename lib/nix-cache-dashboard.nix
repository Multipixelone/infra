{ lib }:
let
  viz = import ./grafana.nix { inherit lib; };
  inherit (viz) panel row units;

  ncro = ''job="ncro",instance="link"'';
  harmonia = ''job="harmonia",instance="link"'';
  scrapes = ''up{job=~"ncro|harmonia",instance="link"}'';
  localUpstream = "http://127.0.0.1:5051";
  narinfo = ''${harmonia},path="/{hash}.narinfo"'';
  nar = ''${harmonia},method="GET",path=~"/nar/.*"'';
  interfaces = ''job="link-node",instance="link",device=~"en.*|wl.*"'';

  # Sum after increase/rate so a reset in one series cannot affect its peers.
  total = metric: "sum(increase(${metric}[$__range]))";
  perSecond = metric: "sum(rate(${metric}[$__rate_interval]))";
  # Filter, don't clamp: quiet intervals have neither a share nor a mean.
  ratio = numerator: denominator: "${numerator} / (${denominator} > 0)";
  mean =
    metric: labels:
    ratio (perSecond "${metric}_sum{${labels}}") (perSecond "${metric}_count{${labels}}");
  attempts = "ncro_narinfo_upstream_attempts_per_resolve";
  successful = ''ncro_narinfo_requests_total{${ncro},status="200"}'';
  wins = "ncro_upstream_race_wins_total";
  constructionP95 =
    labels:
    "histogram_quantile(0.95, sum by (le) (rate(harmonia_http_request_duration_seconds_bucket{${labels}}[$__rate_interval])))";

  fixed = fixedColor: {
    mode = "fixed";
    inherit fixedColor;
  };
  seriesColor =
    name: color:
    viz.overrideByName name [
      {
        id = "color";
        value = fixed color;
      }
    ];
  statusColors =
    map
      (
        status:
        viz.overrideByRegexp status.pattern [
          {
            id = "color";
            value = fixed status.color;
          }
        ]
      )
      [
        {
          pattern = "/ · 404$/";
          color = "gray";
        }
        {
          pattern = "/ · 5[0-9]{2}$/";
          color = "red";
        }
      ];
  upstreamStyle = {
    color.mode = "palette-classic-by-name";
    legend = "{{upstream}}";
    overrides = [
      (viz.overrideByName localUpstream [
        {
          id = "displayName";
          value = "Harmonia · local";
        }
        {
          id = "color";
          value = fixed "purple";
        }
      ])
    ];
  };
  snapshot =
    {
      title,
      description,
      expr,
      color,
      share ? false,
    }:
    panel {
      inherit title description;
      type = "stat";
      w = 4;
      h = 4;
      targets = [
        {
          inherit expr;
          instant = true;
        }
      ];
      unit = if share then units.percentunit else units.none;
      decimals = if share then 1 else 0;
      thresholds = [ { inherit color; } ];
      options.graphMode = "none";
    };
  hostLink = title: url: {
    inherit title url;
    type = "link";
    icon = "dashboard";
    keepTime = true;
    includeVars = false;
    targetBlank = false;
  };
in
viz.dashboard {
  uid = "nix-cache";
  title = "Nix cache · Link";
  tags = [
    "provisioned"
    "nix-cache"
  ];
  description = "Link’s ncro router and local Harmonia cache. Proof and legacy requests can reach Harmonia directly. Clients that fall back to cache.nixos.org directly are invisible here.";
  from = "now-24h";
  refresh = "1m";
  links = viz.defaultNavLinks ++ [
    (hostLink "Link host" "/d/fleet/fleet?var-node=link")
    (hostLink "Compare hosts" "/d/nix-host-combined/nix-host-combined")
  ];
  rows = [
    [ (row "At a glance") ]
    [
      (panel {
        title = "Latest scrapes";
        type = "stat";
        w = 4;
        h = 4;
        description = "Prometheus reachability at the end of the range. A successful scrape does not verify upstream health or NAR delivery.";
        targets = [
          {
            expr = scrapes;
            legend = "{{job}}";
            instant = true;
          }
        ];
        mappings = viz.boolMapping { };
        options = {
          graphMode = "none";
          textMode = "value_and_name";
          orientation = "vertical";
        };
      })
      (snapshot {
        title = "Narinfo requests";
        description = "Estimated total requests to ncro in the selected range, including ordinary misses.";
        expr = total "ncro_narinfo_requests_total{${ncro}}";
        color = "blue";
      })
      (snapshot {
        title = "NAR handler entries";
        description = "Estimated calls to ncro’s NAR handler in the selected range. These are not completed downloads.";
        expr = total "ncro_nar_requests_total{${ncro}}";
        color = "blue";
      })
      (snapshot {
        title = "SQLite routes";
        description = "Latest count of stored routes at the end of the range. ncro refreshes this gauge every five minutes.";
        expr = "ncro_route_entries{${ncro}}";
        color = "text";
      })
      (snapshot {
        title = "Positive hit share";
        description = "Of the narinfo requests ncro answered with HTTP 200 in this range, how many came from its positive cache? Misses can also end in an unsuccessful lookup.";
        expr = ratio (total "ncro_narinfo_cache_hits_total{${ncro}}") (total successful);
        share = true;
        color = "green";
      })
      (snapshot {
        title = "Local win share";
        description = "Harmonia’s share of all upstream races won in the selected range. Cache hits that skip the race do not count.";
        expr = ratio (total ''${wins}{${ncro},upstream="${localUpstream}"}'') (total "${wins}{${ncro}}");
        share = true;
        color = "purple";
      })
    ]
    [ (row "ncro · Requests and routing") ]
    [
      (panel {
        title = "Router traffic";
        description = "ncro groups ordinary narinfo misses and failures under error. Compare with upstream outcomes before treating these as outages. NAR counts are handler entries only.";
        unit = units.reqps;
        targets = [
          {
            expr = perSecond successful;
            legend = "Narinfo · 200";
          }
          {
            expr = perSecond ''ncro_narinfo_requests_total{${ncro},status="error"}'';
            legend = "Narinfo · miss or error";
          }
          {
            expr = perSecond "ncro_nar_requests_total{${ncro}}";
            legend = "NAR · handler entries";
          }
        ];
        overrides = [
          (seriesColor "Narinfo · 200" "green")
          (seriesColor "Narinfo · miss or error" "gray")
          (seriesColor "NAR · handler entries" "blue")
        ];
      })
      (panel {
        title = "Upstream lookup outcomes";
        description = "One result per upstream resolution, not per incoming request or individual attempt. A confirmed miss is normal. An unconfirmed miss is inconclusive; unavailable means resolution failed.";
        expr = "sum by (result) (rate(${attempts}_count{${ncro}}[$__rate_interval]))";
        legend = "{{result}}";
        unit = units.ops;
        overrides = [
          (seriesColor "success" "green")
          (seriesColor "not_found" "gray")
          (seriesColor "not_found_unconfirmed" "orange")
          (seriesColor "unavailable" "red")
        ];
      })
    ]
    [
      (panel {
        title = "Cache decisions and upstream work";
        description = "These counts overlap. A miss can trigger several attempts, and several callers can wait on the same lookup. Negative hits reuse an earlier miss.";
        unit = units.ops;
        h = 9;
        targets = [
          {
            expr = perSecond "ncro_narinfo_cache_hits_total{${ncro}}";
            legend = "Positive hits";
          }
          {
            expr = perSecond "ncro_narinfo_cache_misses_total{${ncro}}";
            legend = "Cache misses";
          }
          {
            expr = perSecond "ncro_narinfo_memory_negative_hits_total{${ncro}}";
            legend = "Negative hits";
          }
          {
            expr = perSecond "ncro_narinfo_singleflight_waiters_total{${ncro}}";
            legend = "Shared lookup waiters";
          }
          {
            expr = perSecond "ncro_narinfo_upstream_attempts_total{${ncro}}";
            legend = "Upstream attempts";
          }
        ];
        overrides = [
          (seriesColor "Positive hits" "green")
          (seriesColor "Cache misses" "gray")
          (seriesColor "Negative hits" "purple")
          (seriesColor "Shared lookup waiters" "yellow")
          (seriesColor "Upstream attempts" "blue")
        ];
      })
      (panel {
        title = "Mean attempts per lookup";
        description = "Average number of upstream attempts across all resolution outcomes. Gaps mean no measured lookups.";
        expr = mean attempts ncro;
        legend = "Attempts";
        unit = units.none;
        decimals = 2;
        color = fixed "blue";
        options.legend.showLegend = false;
        w = 6;
        h = 9;
      })
      (panel {
        title = "Mean global permit wait";
        description = "Average time ncro waited for permission to start upstream work. This excludes the upstream request itself.";
        expr = mean "ncro_narinfo_race_wait_seconds" ''${ncro},kind="global"'';
        legend = "Wait";
        unit = units.seconds;
        color = fixed "yellow";
        options.legend.showLegend = false;
        w = 6;
        h = 9;
      })
    ]
    [ (row "Upstream races") ]
    [
      (panel (
        upstreamStyle
        // {
          title = "Race wins by upstream";
          description = "Which cache won the narinfo lookup? Link tries local Harmonia first. Winning a lookup does not imply a NAR was transferred.";
          expr = "sum by (upstream) (rate(${wins}{${ncro}}[$__rate_interval]))";
          unit = units.ops;
        }
      ))
      (panel (
        upstreamStyle
        // {
          title = "Winning HEAD latency · p95";
          description = "Only winning HEAD requests are timed. Losing attempts, timeouts, NAR streams and end-to-end client latency are not represented.";
          expr = "histogram_quantile(0.95, sum by (le, upstream) (rate(ncro_upstream_latency_seconds_bucket{${ncro}}[$__rate_interval])))";
          unit = units.seconds;
        }
      ))
    ]
    [ (row "Harmonia · Local responses") ]
    [
      (panel {
        title = "Narinfo by method and status";
        description = "Only narinfo paths. HEAD checks for a local match; a 404 is an ordinary miss. Proof requests can bypass ncro.";
        expr = "sum by (method, status) (rate(harmonia_http_requests_total{${narinfo}}[$__rate_interval]))";
        legend = "{{method}} · {{status}}";
        unit = units.reqps;
        color.mode = "palette-classic-by-name";
        overrides = statusColors;
        options.legend.calcs = [ "max" ];
        w = 8;
      })
      (panel {
        title = "NAR GET by status";
        description = "Includes legacy and proof requests that bypass ncro. The response status does not confirm that the client received the full stream.";
        expr = "sum by (status) (rate(harmonia_http_requests_total{${nar}}[$__rate_interval]))";
        legend = "GET · {{status}}";
        unit = units.reqps;
        color.mode = "palette-classic-by-name";
        overrides = statusColors;
        options.legend.calcs = [ "max" ];
        w = 8;
      })
      (panel {
        title = "Response construction · p95";
        description = "Time Harmonia spent preparing the HTTP response, across statuses. This stops before streaming the NAR body.";
        unit = units.seconds;
        targets = [
          {
            expr = constructionP95 narinfo;
            legend = "Narinfo";
          }
          {
            expr = constructionP95 nar;
            legend = "NAR GET";
          }
        ];
        w = 8;
      })
    ]
    [ (row "Host context") ]
    [
      (panel {
        title = "Link · Service activity";
        type = "state-timeline";
        description = "Systemd active state, not request health. The Nix daemon can be socket-activated. Gaps indicate missing samples.";
        expr = ''node_systemd_unit_state{job="link-node",instance="link",state="active",name=~"(ncro|harmonia|nginx|nix-daemon|forgejo-runner-link)[.]service"}'';
        legend = "{{name}}";
        mappings = viz.boolMapping {
          trueText = "ACTIVE";
          falseText = "INACTIVE";
          falseColor = "gray";
        };
        options.connectNulls = false;
        h = 6;
        w = 15;
      })
      (panel {
        title = "Link · Scrape history";
        type = "state-timeline";
        description = "Prometheus scrape results. A failed scrape is distinct from a missing sample or a quiet cache.";
        expr = scrapes;
        legend = "{{job}}";
        mappings = viz.boolMapping { };
        options.connectNulls = false;
        h = 6;
        w = 9;
      })
    ]
    [
      (panel {
        title = "Link · CPU and I/O pressure";
        description = "Share of time at least one task on Link waited for CPU or I/O. Includes builds and all other workloads.";
        unit = units.percentunit;
        targets = [
          {
            expr = ''rate(node_pressure_cpu_waiting_seconds_total{job="link-node",instance="link"}[$__rate_interval])'';
            legend = "CPU";
          }
          {
            expr = ''rate(node_pressure_io_waiting_seconds_total{job="link-node",instance="link"}[$__rate_interval])'';
            legend = "I/O";
          }
        ];
        w = 8;
      })
      (panel {
        title = "Link · Network traffic";
        description = "All traffic on Link’s Ethernet and Wi-Fi interfaces, not cache throughput. Outbound traffic is mirrored below zero.";
        unit = units.bitsPerSecond;
        targets = [
          {
            expr = "${perSecond "node_network_receive_bytes_total{${interfaces}}"} * 8";
            legend = "Inbound";
          }
          {
            expr = "${perSecond "node_network_transmit_bytes_total{${interfaces}}"} * 8";
            legend = "Outbound";
          }
        ];
        overrides = [ (viz.negativeY "/^Outbound$/") ];
        w = 8;
      })
      (panel {
        title = "Available space · /nix/store";
        description = "Free space available to ordinary users on each store filesystem, not the size of cached paths. Select a host to inspect it.";
        expr = ''max by (instance) (node_filesystem_avail_bytes{mountpoint="/nix/store",instance=~"link|impa|iot|marin"})'';
        legend = "{{instance}}";
        unit = units.bytes;
        links = [
          (viz.dataLink {
            title = "Open host details";
            url = "/d/fleet/fleet?var-node=\${__field.labels.instance}&\${__url_time_range}";
          })
        ];
        w = 8;
      })
    ]
  ];
}
