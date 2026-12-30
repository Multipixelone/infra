{ config, lib, ... }:
let
  inherit (config.commonplace) notebook privateApi;
  # A retained destination keeps authority-only discovery and status reachable.
  enabled =
    privateApi.enable
    && config.servicePublication.rollout.enableLocalCutover
    && (notebook.enable || notebook.destination != null);
  inherit (config.flake.servicePublicationInventory.applications.commonplace) canonical;

  zone = "commonplace_notebook";
  operations = [
    "begin"
    "part"
    "commit"
    "status"
  ];
  errors = {
    "400" = "invalid_request";
    "403" = "forbidden";
    "405" = "method_not_allowed";
    "413" = "too_large";
    "503" = "unavailable";
  };

  # Android requires an uncompressed reply with an exact Content-Length.
  replyConfig = ''
    gzip off;
    # Idle guards, not absolute deadlines. The gateway bounds its own exchange.
    client_body_timeout 5s;
    send_timeout 5s;
    lingering_timeout 2s;
    lingering_time 5s;
  '';

  mkOperation =
    rootLocation: operation:
    lib.nameValuePair "= /v1/notebook/${operation}" {
      inherit (rootLocation) proxyPass;
      # A location's own headers replace inherited ones; keep nixpkgs from
      # appending forwarding headers and a second Host.
      recommendedProxySettings = false;
      extraConfig = replyConfig + ''
        error_page 400 @${zone}_400;
        error_page 403 @${zone}_403;
        error_page 405 @${zone}_405;
        error_page 413 @${zone}_413;
        error_page 500 502 503 504 =503 @${zone}_503;

        # Returns run before allow/deny. Enforce the root's trusted CIDRs
        # in the rewrite phase, before any request checks or proxying.
        if ($service_publication_trusted = 0) {
          return 403;
        }
        # The location matches a normalized path. Require the original
        # origin-form target, without a query, over HTTP/1.1.
        if ($request !~ "^[^ ]+ /v1/notebook/${operation} HTTP/1\.1$") {
          return 400;
        }
        if ($http_host !~* "^${lib.escapeRegex canonical}$") {
          return 400;
        }
        # nginx drops or rewrites most of these, hiding them from the gateway.
        set $commonplace_notebook_framing "$http_transfer_encoding$http_te$http_expect$http_upgrade$http_http2_settings$http_trailer$http_content_encoding";
        if ($commonplace_notebook_framing != "") {
          return 400;
        }
        if ($request_method != POST) {
          return 405;
        }
        if ($http_connection !~* "^close$") {
          return 400;
        }
        if ($http_content_length !~ "^[1-9][0-9]*$") {
          return 400;
        }

        # One zone and key across all four operations.
        limit_conn ${zone} 2;
        limit_conn_status 503;

        client_max_body_size 64k;
        client_body_buffer_size 64k;
        # Stream both ways: gateway admission precedes the body, and neither
        # direction can spill to a temporary file.
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_max_temp_file_size 0;
        proxy_cache off;
        proxy_next_upstream off;
        proxy_redirect off;
        # Pass gateway JSON errors and authentication challenges unchanged.
        proxy_intercept_errors off;

        proxy_http_version 1.1;
        # Equal to the client's Host, which was checked above.
        proxy_set_header Host $host;
        proxy_set_header Connection close;
        # Strip client-supplied forwarding headers as well as nginx's defaults.
        proxy_set_header X-Real-IP "";
        proxy_set_header X-Forwarded-For "";
        proxy_set_header X-Forwarded-Proto "";
        proxy_set_header X-Forwarded-Host "";
        proxy_set_header X-Forwarded-Server "";

        proxy_connect_timeout 1s;
        proxy_send_timeout 5s;
        proxy_read_timeout 6s;
      '';
    };

  mkError =
    status: error:
    lib.nameValuePair "@${zone}_${status}" {
      extraConfig =
        replyConfig
        + ''
          default_type application/json;
          add_header Cache-Control no-store always;
        ''
        + lib.optionalString (status == "405") ''
          add_header Allow POST always;
        ''
        + ''
          return ${status} "{\"version\":1,\"error\":\"${error}\"}";
        '';
    };
in
{
  configurations.nixos.link.module =
    { config, ... }:
    {
      services.nginx = lib.mkIf enabled {
        commonHttpConfig = ''
          limit_conn_zone $server_name zone=${zone}:1m;
        '';
        virtualHosts.${canonical}.locations =
          let
            # Reuse the generated backend; mkOperation checks client trust.
            rootLocation = config.services.nginx.virtualHosts.${canonical}.locations."/";
          in
          lib.listToAttrs (map (mkOperation rootLocation) operations) // lib.mapAttrs' mkError errors;
      };
    };
}
