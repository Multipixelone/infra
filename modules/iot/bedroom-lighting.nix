# The coordinator publishes desired WLED state; the renderer owns the device.
# Commute wake reconciliation is the only caller of the wake-specific commands.
{
  configurations.nixos.iot.module =
    { config, lib, ... }:
    let
      timing = import ../../lib/commute-alarm.nix;
      fadeSeconds = toString (timing.lightFadeMinutes * 60);
      ledger = "input_text.bedroom_lighting_ledger";
      request = "input_text.bedroom_lighting_request";
      setText = entity_id: value: {
        service = "input_text.set_value";
        target = { inherit entity_id; };
        data = { inherit value; };
      };
      when = value_template: {
        condition = "template";
        inherit value_template;
      };
      call = command: {
        service = "script.bedroom_lighting";
        data = { inherit command; };
      };
      owner = "input_text.commute_alarm_light_owner";
      override = "select.fairy_lights_live_override";
      # Shared by the coordinator and the brightness caps: `stored` is the
      # parsed v1 ledger.
      ledgerValid = ''
        stored is mapping and stored | count == 6
          and stored.get('base') is sequence and stored.base is not string
          and stored.base is not mapping and stored.base | count == 3
          and stored.base[0] in ['idle', 'day', 'night', 'off']
          and stored.base[1] is integer and stored.base[2] is integer
          and 0 <= stored.base[1] <= stored.base[2]
          and stored.get('w') is number and stored.w is not boolean and stored.w >= 0
          and stored.get('f') is boolean and (stored.w > 0 or not stored.f)
          and stored.get('c') is number and stored.c is not boolean and stored.c >= 0
          and (stored.w == 0 or stored.w != stored.c)
          and stored.get('n') is integer and stored.n >= 0
          and stored.get('g') is integer and stored.g > 0'';

      num = key: "o.get('${key}') is number and o.get('${key}') is not boolean";

      # Brightness caps for the CURRENT request, re-read at each device write.
      # Only a valid ledger whose generation matches the published request
      # authorizes anything; Off/idle and stale or foreign epochs yield none.
      caps = ''
        {% set raw = states('${ledger}') %}
        {% set stored = raw[3:] | from_json(none) if raw.startswith('v1:') else none %}
        {% set rq = states('${request}') %}
        {% set req = rq[3:] | from_json(none) if rq.startswith('v1:') else none %}
        {% set o = states('${owner}') %}
        {% set o = o[3:] | from_json(none) if o.startswith('v1:') else none %}
        {# Only explicit v1:{} or a complete alarm owner record (as in the
           wake-window reconciler) is trusted; partial records fail closed. #}
        {% set owner_valid = o is mapping and (o | count == 0 or (
          o.get('p') in ['probe', 'link', 'take', 'held', 'unlink', 'release', 'released']
          and ${num "w"} and o.w > 0 and ${num "d"} and o.d > 0
          and o.get('s') is string and (not o.s or o.s | regex_match('^[a-f0-9]{32}$'))
          and o.get('o') is string and o.get('r') in ['on', 'off']
          and ${num "c"} and ${num "a"})) %}
        {% set ns = namespace(id=''', nanoleaf=none, wled=none) %}
        {% if (${ledgerValid}) and owner_valid and req is mapping %}
          {% set phase = o.get('p', ''') %}
          {% set ow = o.get('w', 0) %}
          {% if stored.w %}
            {% set mode, start, end = ('fallback' if stored.f else 'wake'), stored.w - ${fadeSeconds}, stored.w %}
          {% else %}
            {% set mode, start, end = stored.base %}
          {% endif %}
          {% set id = '%032x' | format(stored.g) %}
          {% if req == dict(id=id, mode=(mode if mode != 'idle' else 'off'), at=start, end=end) %}
            {% set ns.id = id %}
            {% if mode in ['day', 'night']
               and not (ow > 0 and ow != stored.c and phase in ['probe', 'link', 'take', 'held'])
               and (end - start <= 3 or as_timestamp(now()) >= end) %}
              {# Manual selections cap at once; scheduled Night after its fade. #}
              {% set ns.nanoleaf = 70 if mode == 'day' else 14 %}
              {% set ns.wled = 245 if mode == 'day' else 210 %}
            {% elif mode == 'wake' and ow == stored.w and phase == 'link' %}
              {% set ns.nanoleaf = 70 %}
              {% set ns.wled = 245 %}
            {% elif mode == 'fallback' and ow == stored.w and phase in ['take', 'held'] %}
              {# HA's native fade owns WLED; cap Nanoleaf only. #}
              {% set ns.nanoleaf = 70 %}
            {% endif %}
            {% if phase in ['take', 'held', 'release'] or states('${override}') != '0' %}
              {% set ns.wled = none %}
            {% endif %}
          {% endif %}
        {% endif %}
        {{ dict(id=ns.id, nanoleaf=ns.nanoleaf, wled=ns.wled) }}
      '';
      # Each device authorizes, writes and records success independently:
      # one failure never blocks or marks the other.
      applyCap = key: helper: [
        { variables."${key}_caps" = caps; }
        {
          "if" = [
            (when "{{ ${key}_caps.${key} is integer and states('${helper}') != ${key}_caps.id }}")
          ];
          "then" = [
            {
              service = "rest_command.bedroom_${key}_brightness";
              data.brightness = "{{ ${key}_caps.${key} }}";
              response_variable = "${key}_response";
              continue_on_error = true;
            }
            {
              "if" = [
                (when ''
                  {{ ${key}_response is defined and ${key}_response is mapping
                     and ${key}_response.status is integer and 200 <= ${key}_response.status < 300 }}
                '')
              ];
              "then" = [ (setText helper "{{ ${key}_caps.id }}") ];
            }
          ];
        }
      ];
    in
    lib.mkIf (config.bedroomLighting.enable or false) {
      services.home-assistant.config.input_text = {
        # No initial: HA restores both the scene selection and its epoch fences.
        bedroom_lighting_ledger = {
          name = "Bedroom lighting coordinator ledger";
          max = 255;
        };
        bedroom_lighting_request = {
          name = "Bedroom lighting renderer request";
          max = 255;
        };
        # Explicit empty initial: after a restart, caps are reapplied once.
        bedroom_lighting_nanoleaf_applied = {
          name = "Bedroom Nanoleaf applied brightness request";
          max = 32;
          initial = "";
        };
        bedroom_lighting_wled_applied = {
          name = "Bedroom WLED applied brightness request";
          max = 32;
          initial = "";
        };
      };

      # Brightness only: no power, effect or color fields; WLED never
      # propagates the change over UDP sync.
      services.home-assistant.config.rest_command = {
        bedroom_nanoleaf_brightness = {
          # The secret is the full device URL including its auth token.
          url = "!include ${config.age.secrets.nanoleaf-token.path}";
          method = "put";
          content_type = "application/json";
          timeout = 5;
          payload = ''{"brightness": {"value": {{ brightness | int }}, "duration": 0}}'';
        };
        bedroom_wled_brightness = {
          url = "http://192.168.5.12/json/state";
          method = "post";
          content_type = "application/json";
          timeout = 5;
          payload = ''{"bri": {{ brightness | int }}, "udpn": {"nn": true}}'';
        };
      };

      iotHass.nixScripts = [
        {
          id = "bedroom_lighting";
          alias = "Bedroom lighting";
          mode = "queued";
          max = 20;
          fields = {
            command = {
              description = "day, night, off, tick, wake, fallback, finish, or cancel";
              required = true;
            };
            wake_at.description = "First alarm, as numeric Unix seconds (for wake, fallback, finish, or cancel)";
          };
          sequence = [
            # Read the restored helpers inside the queue, not at service admission.
            (when "{{ command | default('') in ['day', 'night', 'off', 'tick', 'wake', 'fallback', 'finish', 'cancel'] }}")
            {
              variables = {
                raw = "{{ states('${ledger}') }}";
                owner_raw = "{{ states('input_text.commute_alarm_light_owner') }}";
                instant = "{{ as_timestamp(now()) }}";
                # HA's local timezone is America/New_York. Comparing Unix seconds
                # to the first occurrence excludes the repeated hour on fall-back.
                night_at = "{{ as_timestamp(today_at('01:00').replace(fold=0)) | int }}";
              };
            }
            {
              variables = {
                stored = "{{ raw[3:] | from_json(none) if raw.startswith('v1:') else none }}";
                owner = "{{ owner_raw[3:] | from_json(none) if owner_raw.startswith('v1:') else none }}";
                at = "{{ instant | int }}";
                wake = "{{ wake_at if wake_at is defined and wake_at is number and wake_at is not boolean else 0 }}";
              };
            }
            {
              variables = {
                # base is [mode, start, end]; w is active wake, f is fallback;
                # c fences terminal wake epochs, n records the scheduled Night,
                # and g is the monotonically increasing request generation.
                valid = "{{ ${ledgerValid} }}";
                owner_wake = "{{ owner.w if owner is mapping and owner.get('w') is number and owner.get('w') is not boolean else 0 }}";
                owner_phase = "{{ owner.get('p', '') if owner is mapping else '' }}";
              };
            }
            # Corrupt/unavailable ledger cannot authorize a replay. Explicit
            # All off can still recover it into the safe suspended state.
            (when "{{ valid or raw in ['unknown', ''] or command == 'off' }}")
            {
              variables.old = "{{ stored if valid else dict(base=['idle', 0, 0], w=0, f=false, c=0, n=0, g=0) }}";
            }
            {
              variables.next = ''
                {% set s = namespace(base=old.base, w=old.w, f=old.f, c=old.c, n=old.n, issue=false) %}
                {% set terminal = none %}
                {% if old.w and owner_wake == old.w %}
                  {% if command in ['finish', 'cancel'] and wake == old.w and owner_phase in ['unlink', 'release'] %}
                    {% set terminal = command %}
                  {% elif command == 'tick' and owner_phase == 'released' and owner.get('f') is boolean %}
                    {# The alarm can restore its controls even if the scene write failed. #}
                    {% set terminal = 'finish' if owner.f else 'cancel' %}
                  {% endif %}
                {% endif %}
                {% if command == 'off' %}
                  {% set c = owner_wake if owner_phase in ['probe', 'link', 'take', 'held', 'unlink', 'release'] and owner_wake > 0 else (old.w or old.c) %}
                  {% if old.base[0] != 'off' or old.w or c != old.c %}
                    {% set s.base = ['off', at, at] %}
                    {% set s.w = 0 %}
                    {% set s.f = false %}
                    {% set s.c = c %}
                    {% set s.issue = true %}
                  {% endif %}
                {% elif command in ['wake', 'fallback'] and wake == owner_wake
                   and wake > 0 and wake != old.c and instant >= wake - ${fadeSeconds}
                   and owner_phase in (['probe', 'link', 'take', 'held'] if command == 'wake' else ['take', 'held']) %}
                  {% if old.w != wake or (command == 'fallback' and not old.f) %}
                    {# The serial alarm owner can replace an interrupted epoch.
                       No terminal decision for the old epoch can affect this one. #}
                    {% if old.w and old.w != wake %}
                      {% set s.c = old.w %}
                    {% endif %}
                    {% set s.w = wake %}
                    {% set s.f = command == 'fallback' %}
                    {% set s.issue = true %}
                  {% endif %}
                {% elif terminal is not none %}
                  {% set s.w = 0 %}
                  {% set s.f = false %}
                  {% set s.c = old.w %}
                  {% set s.issue = true %}
                  {% if terminal == 'finish' or old.base[0] == 'idle' %}
                    {% set s.base = ['day', at, at + 3] %}
                  {% endif %}
                {% elif command in ['day', 'night'] and not old.w
                   and not (owner_wake > 0 and owner_wake != old.c and owner_phase in ['probe', 'link', 'take', 'held']) %}
                  {# Retapping a settled mode is a new explicit user request. #}
                  {% set s.base = [command, at, at + 3] %}
                  {% set s.issue = true %}
                {% elif command == 'tick' and night_at > old.n and night_at <= at < night_at + 1800 %}
                  {% set s.n = night_at %}
                  {% if not old.w and old.base[0] != 'off' and old.base[1] < night_at
                     and not (owner_wake > 0 and owner_wake != old.c and owner_phase in ['probe', 'link', 'take', 'held']) %}
                    {% set s.base = ['night', night_at, night_at + 1800] %}
                    {% set s.issue = true %}
                  {% endif %}
                {% endif %}
                {{ dict(base=s.base, w=s.w, f=s.f, c=s.c, n=s.n,
                        g=([old.g + 1, (instant * 1000000) | int] | max) if s.issue else old.g) }}
              '';
            }
            {
              # Persist intent before publishing. The next run repairs an
              # interrupted write without reissuing a fresh request ID.
              "if" = [ (when "{{ next != old }}") ];
              "then" = [ (setText ledger "{{ 'v1:' ~ (next | to_json) }}") ];
            }
            (when "{{ next.g > 0 and (not next.w or (next.w == owner_wake and owner_phase in ['probe', 'link', 'take', 'held'])) }}")
            {
              variables.payload = ''
                {% if next.w %}
                  {% set mode, start, end = ('fallback' if next.f else 'wake'), next.w - ${fadeSeconds}, next.w %}
                {% else %}
                  {% set mode, start, end = next.base %}
                {% endif %}
                {{ 'v1:' ~ (dict(id=('%032x' | format(next.g)), mode=(mode if mode != 'idle' else 'off'), at=start, end=end) | to_json) }}
              '';
            }
            (when "{{ states('${request}') != payload }}")
            (setText request "{{ payload }}")
          ];
        }
        {
          id = "bedroom_lighting_all_off";
          alias = "All lights off (suspend bedroom lighting)";
          mode = "queued";
          sequence = [
            ((call "off") // { continue_on_error = true; })
            {
              service = "light.turn_off";
              target.entity_id = "all";
            }
          ];
        }
      ];

      iotHass.nixAutomations = [
        {
          id = "bedroom_lighting_tick";
          alias = "Bedroom lighting: scheduled Night and restart recovery";
          mode = "single";
          trigger = [
            {
              platform = "homeassistant";
              event = "start";
            }
            {
              platform = "time_pattern";
              minutes = "/1";
            }
          ];
          action = [ (call "tick") ];
        }
        {
          id = "bedroom_lighting_brightness";
          alias = "Bedroom lighting: Nanoleaf and WLED brightness caps";
          mode = "restart";
          trigger = [
            {
              platform = "state";
              entity_id = [
                request
                owner
                override
              ];
            }
            {
              platform = "homeassistant";
              event = "start";
            }
            {
              platform = "time_pattern";
              minutes = "/1";
            }
          ];
          action =
            applyCap "nanoleaf" "input_text.bedroom_lighting_nanoleaf_applied"
            ++ applyCap "wled" "input_text.bedroom_lighting_wled_applied";
        }
      ];
    };
}
