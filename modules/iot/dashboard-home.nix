# nixos-home — a declarative, Nix-generated home dashboard.
#
# This IS the iPad kiosk, and the single source of truth for it: people
# locations, per-person calendars, the shopping list, the subway board, weather,
# cleaning status and light scenes, as a YAML-mode dashboard generated from Nix,
# so it regenerates on every rebuild with no manual ha-mcp push. It supersedes
# the old storage-mode `main-home` dashboard, which was UI-managed (never in
# this repo) and has since been deleted.
#
# It also owns the FULL set of custom Lovelace modules for this host (the single
# `customLovelaceModules` list): emitting any `lovelace.resources` flips HA to
# yaml resource_mode, which orphans HACS's storage resource collection, so every
# `custom:` card a dashboard uses must be declared here or it renders as "Custom
# element doesn't exist". See DASHBOARD.md. roomieorder.nix consumes `mushroom`
# from this list (it no longer declares its own).
#
# This dashboard REPLACES the storage kiosk: the iPad (vnc-ipad.nix) points at
# /nixos-home/home?kiosk. It carries the full kiosk: the home view plus the
# cleaning, lights and week sub-views (all declarative here). The Reorder chip
# crosses to the separate `nixos-reorder` dashboard (same catalog.json generator,
# so not a second source of truth); that dashboard has a Back chip home.
#
# The home view's "Today" column carries the shared ChoreOps state — a points
# leaderboard + a "needs doing" strip — folded in directly under the day's
# agenda (the chores are due today, so they read as part of "today" rather than
# floating in their own auto-placed column). Those cards tap through to
# ChoreOps's own auto-managed `cod-chores` storage dashboard for the actionable
# claim/approve UI. Those links intentionally OMIT `?kiosk` so HA's
# chrome (sidebar + per-person view tabs) stays available on cod-chores: it is
# integration-managed, so we never edit it to add our own back/nav chrome.
# `?kiosk` chrome (hidden header/sidebar) is the kiosk-mode plugin, declared below.
_: {
  configurations.nixos.iot.module =
    # roomieorderButtons is shared from modules/iot/roomieorder.nix via
    # _module.args — the catalog-derived HA grids. We splice Finn's personal
    # reorder grid (dashboardCardsByOwner."Finn") into his existing view below.
    {
      config ? { },
      pkgs,
      lib,
      roomieorderButtons,
      ...
    }:
    let
      yamlFormat = pkgs.formats.yaml { };
      bedroomLighting = config.bedroomLighting.enable or false;

      # Finn's personal reorder grid (owner-tagged catalog items, kept OFF the
      # shared Reorder dashboard). `or null` so this evaluates safely before any
      # Finn-owned item exists in the (secrets) catalog — no Finn items → no
      # Reorder section appended to finnView below.
      finnReorderGrid = roomieorderButtons.dashboardCardsByOwner.Finn or null;

      # ── Subway board (Utica Av northbound → Manhattan) ──────────────────
      # `sensor.utica_av_northbound` (modules/iot/homeassistant.nix) merges the
      # A and the C, drops every train too close to walk to, and exposes what's
      # left as a `trains` list of {route, mins}. The station is ~10 minutes
      # away, so the first entry is always a train you can actually make.
      subwaySensor = "sensor.utica_av_northbound";
      subwayWalkMinutes = 10;
      # At the walk time the choice is "leave now", not "soon" — colour it that
      # way for the couple of minutes of slack you actually have.
      subwayLeaveNowMinutes = subwayWalkMinutes + 2;
      subwayTrains = "{% set trains = state_attr('${subwaySensor}', 'trains') or [] %}";

      subwayBadge = {
        type = "custom:mushroom-template-badge";
        content = "${subwayTrains}{{ (trains[0].route ~ ' ' ~ trains[0].mins ~ 'm') if trains else '—' }}";
        icon = "mdi:subway-variant";
        color = "${subwayTrains}{% if trains and trains[0].mins <= ${toString subwayLeaveNowMinutes} %}orange{% else %}primary{% endif %}";
      };

      subwayCard = {
        type = "markdown";
        content = ''
          ${subwayTrains}
          ### ↑ Manhattan · ${toString subwayWalkMinutes} min walk

          # {% if trains %}{% for t in trains %}<span><span>{{ t.route }}</span>{{ t.mins }}{% if loop.first %}<small> min</small>{% endif %}</span> {% endfor %}{% else %}—{% endif %}'';
        # The markdown card sanitises its HTML: `<span>` survives, `class=` does
        # not, so the structure has to carry the styling. Each train is its own
        # outer span (one row item) wrapping a bullet span.
        card_mod.style."ha-markdown$" = ''
          /* One train: kept whole, so a narrow column wraps between trains
             rather than between a bullet and the time it labels. */
          h1 > span {
            display: inline-block;
            white-space: nowrap;
            margin-right: 0.35em;
          }
          /* The MTA bullet. The A and the C are both IND Eighth Av blue, so the
             letter — never the colour — is what tells them apart. Sized off the
             number it labels so it stays subordinate to the time. */
          h1 > span > span {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            width: 1.5em;
            height: 1.5em;
            border-radius: 50%;
            background-color: #0039A6;
            color: #fff;
            font-weight: 700;
            font-size: 0.5em;
            vertical-align: middle;
            margin-right: 0.25em;
          }
          h1 {
            font-variant-numeric: tabular-nums;
            letter-spacing: -0.02em;
          }
          h3 {
            opacity: 0.65;
          }
        '';
      };

      # Per-person "today" agenda. Swaps the kiosk's unpackaged `custom:today-card`
      # for atomic-calendar-revive (in nixpkgs) limited to a single day, so the
      # whole dashboard stays declarable from Nix.
      calendarToday = cal: color: {
        type = "custom:atomic-calendar-revive";
        name = "Today";
        maxDaysToShow = 1;
        maxEventCount = 10;
        showLoader = false;
        showDate = false;
        showLocation = false;
        showCalendarName = false;
        showNoEventsForToday = true;
        hideFinishedEvents = true;
        disableEventLink = true;
        compactMode = true;
        hoursOnSameLine = true;
        eventDateFormat = "ddd MMM D";
        language = "en";

        # Colour + typography polish so the agenda reads as a designed card
        # rather than a flat grey list: titles/bars carry the member's accent,
        # a "now" line marks the current time, and finished items dim instead
        # of vanishing so the day still has shape by evening.
        showColors = true;
        showCurrentEventLine = true;
        showProgressBar = true;
        dimFinishedEvents = true;
        showRelativeTime = true;
        eventTitleSize = 95;
        timeSize = 78;
        nameColor = color;
        dayWrapperLineColor = color;
        eventBarColor = color;
        defaultColor = "var(--primary-text-color)";

        entities = [
          {
            entity = cal;
            inherit color;
          }
        ];
        tap_action = {
          action = "navigate";
          navigation_path = "/nixos-home/week?kiosk";
        };

        # Rounded accent card with a faint colour wash + tighter padding so the
        # event rows don't float in dead space.
        card_mod.style = ''
          ha-card {
            border-radius: 18px !important;
            border: none !important;
            border-left: 4px solid ${color} !important;
            box-shadow: 0 2px 12px rgba(0, 0, 0, 0.07) !important;
            background:
              linear-gradient(135deg, ${color}14 0%, transparent 60%),
              var(--ha-card-background, var(--card-background-color)) !important;
            padding: 2px 14px 10px !important;
          }
          /* Compact mode sets line-height: 80% on the card, which jams the
             relative-time row ("(in x hours)") up against the event title.
             Give each event a little vertical breathing room and a gap
             between the title row and the time/relative-time row. */
          .event-right {
            row-gap: 3px !important;
          }
          .event-right-top,
          .event-right-bottom {
            line-height: 1.2 !important;
          }
        '';
      };

      # Back-to-home chip that opens every sub-view (kiosk has no sidebar).
      backChip = {
        type = "custom:mushroom-chips-card";
        alignment = "start";
        chips = [
          {
            type = "template";
            icon = "mdi:arrow-left";
            content = "Back";
            tap_action = {
              action = "navigate";
              navigation_path = "/nixos-home/home?kiosk";
            };
          }
        ];
      };

      # A "clean this room" button → vacuum.clean_area for one cleaning_area_id.
      roomCard = name: icon: color: areaId: {
        type = "custom:mushroom-template-card";
        primary = name;
        inherit icon;
        icon_color = color;
        tap_action = {
          action = "perform-action";
          perform_action = "vacuum.clean_area";
          target.entity_id = "vacuum.vaccum";
          data.cleaning_area_id = [ areaId ];
        };
      };

      # A scene tile → scene.turn_on.
      sceneCard = name: icon: color: scene: {
        type = "custom:mushroom-template-card";
        primary = name;
        inherit icon;
        icon_color = color;
        tap_action = {
          action = "perform-action";
          perform_action = "scene.turn_on";
          target.entity_id = scene;
        };
      };

      bedroomSceneCard = name: icon: color: command: {
        type = "custom:mushroom-template-card";
        primary = name;
        inherit icon;
        icon_color = color;
        tap_action = {
          action = "perform-action";
          perform_action = "script.bedroom_lighting";
          data = { inherit command; };
        };
      };

      # A needle gauge with optional unit / severity.
      gauge =
        {
          entity,
          name,
          min,
          max,
          unit ? null,
          severity ? null,
        }:
        {
          type = "gauge";
          inherit
            entity
            name
            min
            max
            ;
          needle = true;
        }
        // (if unit == null then { } else { inherit unit; })
        // (if severity == null then { } else { inherit severity; });

      # A Mushroom light card with the controls toggled per fixture.
      lightCard =
        {
          entity,
          name,
          icon,
          brightness ? true,
          colorTemp ? false,
          color ? false,
          useLightColor ? false,
          collapsible ? null,
        }:
        {
          type = "custom:mushroom-light-card";
          inherit entity name icon;
        }
        // (if useLightColor then { use_light_color = true; } else { })
        // (if brightness then { show_brightness_control = true; } else { })
        // (if colorTemp then { show_color_temp_control = true; } else { })
        // (if color then { show_color_control = true; } else { })
        // (if collapsible == null then { } else { collapsible_controls = collapsible; });

      # Soft accent card: rounded corners, an accent-coloured left edge and a
      # gentle shadow. Merged into people/calendar cards so each household member
      # is colour-coded and the whole board reads as one cohesive set.
      accentStyle = color: {
        card_mod.style = ''
          ha-card {
            border-radius: 18px !important;
            border: none !important;
            border-left: 4px solid ${color} !important;
            box-shadow: 0 2px 12px rgba(0, 0, 0, 0.07) !important;
          }
        '';
      };

      # ── CommuteCompass alarm controls (Finn view) ──────────────────────────
      # Current wake decisions come ONLY from the daemon's REST-created
      # `sensor.commute_alarm_status` (no YAML declaration; see commutecop
      # docs/alarm-ha-contract.md "Status wire format"), never the legacy
      # input_select mirror. Built conditional cards cannot test attributes or
      # freshness, so a filter.template (auto-entities, already a module here)
      # renders the card list; HA re-renders on every status change and at least
      # once a minute (now()), so a stale export drops its controls.
      #   - unknown (status card, no controls): observed_at invalid/naive/future
      #     or older than statusMaxAgeSeconds; schema != 1; malformed ids or
      #     timestamps; original_at after observed_at; a nap outside `legacy`;
      #     window/final without a locked deadline after original_at; legacy
      #     with one; or an `ended` record for this session;
      #   - controls need a running ring: state ringing, ring.playback running,
      #     audio_failed false, original_at <= started_at <= checked_at <=
      #     observed_at and checked_at itself fresh (starting/stopped/failed
      #     never count);
      #   - window: snooze only, sent as the token
      #     CC_SNOOZE:<session.id>:<ring.id>:window to script.commute_alarm_reconcile,
      #     which re-checks identity/playback/time when pressed — a card
      #     rendered earlier cannot snooze a newer ring or a final. Never Stop
      #     (the daemon treats HA stop as snooze; dismissal is desktop-only);
      #   - final: at/after locked_deadline_at a window is final even if the
      #     last export still says window (the final keeps the same ring id, so
      #     only phase/time move). No Stop/Snooze, "Dismiss at desktop" instead;
      #   - legacy (nap / no-deadline wake): unchanged direct buttons — Stop +
      #     "Snooze 9 min" while running, Stop alone while snoozed.
      # Timestamps accept Z or ±HH:MM (the daemon emits canonical Z only).
      # The nap button sits outside this card and is always available.
      commuteAlarm = import ../../lib/commute-alarm.nix;
      commuteStatus = "sensor.commute_alarm_status";
      commuteAlarmCard = {
        type = "custom:auto-entities";
        card_param = "cards";
        show_empty = false;
        card.type = "vertical-stack";
        filter.template = ''
          {%- macro epoch(v) -%}
            {%- set dt = as_datetime(v, none) if v is string and v is match('^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}([.][0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$') else none -%}
            {{- as_timestamp(dt, -1) if dt is not none and dt.tzinfo is not none else -1 -}}
          {%- endmacro -%}
          {%- set idre = '^[a-f0-9]{32}$' -%}
          {%- set max_age = ${toString commuteAlarm.statusMaxAgeSeconds} -%}
          {%- set s = '${commuteStatus}' -%}
          {%- set now_ts = as_timestamp(now()) -%}
          {%- set raw = states(s) -%}
          {%- set obs = epoch(state_attr(s, 'observed_at')) | float(-1) -%}
          {%- set fresh = obs > 0 and 0 <= now_ts - obs <= max_age
               and state_attr(s, 'schema') == 1 and raw in ['idle', 'ringing', 'snoozed'] -%}
          {%- set session = state_attr(s, 'session') -%}
          {%- set ring = state_attr(s, 'ring') -%}
          {%- set ended = state_attr(s, 'ended') -%}
          {%- set ok = fresh and raw in ['ringing', 'snoozed'] and session is mapping
               and session.get('id') is string and session.get('id') is match(idre)
               and session.get('kind') in ['wake', 'nap']
               and session.get('phase') in ['legacy', 'window', 'final'] -%}
          {%- set sw = epoch(session.get('original_at')) | float(-1) if ok else -1 -%}
          {%- set sd = epoch(session.get('locked_deadline_at')) | float(-1) if ok else -1 -%}
          {%- set ok = ok and 0 < sw <= obs -%}
          {%- if ok and session.phase == 'legacy' -%}
            {%- set ok = session.get('locked_deadline_at') is none -%}
          {%- elif ok -%}
            {%- set ok = session.kind == 'wake' and (sd > sw
                 or (sd == sw and session.phase == 'final' and raw == 'ringing' and obs >= sd)) -%}
          {%- endif -%}
          {%- if ok and ended is mapping -%}
            {%- set last = ended.get(session.kind) -%}
            {%- set ok = not (last is mapping and last.get('session_id') == session.id) -%}
          {%- endif -%}
          {%- if not ok -%}
            {%- set phase = none -%}
          {%- elif session.phase == 'legacy' -%}
            {%- set phase = 'legacy' -%}
          {%- else -%}
            {#- Time moves the phase even before the next export does. -#}
            {%- set phase = 'final' if session.phase == 'final' or now_ts >= sd else 'window' -%}
          {%- endif -%}
          {%- set started = epoch(ring.get('started_at')) | float(-1) if ring is mapping else -1 -%}
          {%- set checked = epoch(ring.get('checked_at')) | float(-1) if ring is mapping else -1 -%}
          {%- set running = ok and raw == 'ringing' and ring is mapping
               and ring.get('id') is string and ring.get('id') is match(idre)
               and ring.get('playback') == 'running'
               and state_attr(s, 'audio_failed') is sameas false
               and sw <= started <= checked <= obs and 0 <= now_ts - checked <= max_age -%}
          {%- set stop = dict(type='button', name='Stop alarm', icon='mdi:alarm-off',
                tap_action=dict(action='perform-action', perform_action='input_button.press',
                                target=dict(entity_id='input_button.commute_alarm_stop')),
                hold_action=dict(action='none'), double_tap_action=dict(action='none')) -%}
          {%- set snooze = dict(type='button', icon='mdi:alarm-snooze',
                tap_action=dict(action='perform-action', perform_action='input_button.press',
                                target=dict(entity_id='input_button.commute_alarm_snooze')),
                hold_action=dict(action='none'), double_tap_action=dict(action='none')) -%}
          {%- set quiet = dict(tap_action=dict(action='none'), hold_action=dict(action='none'),
                double_tap_action=dict(action='none')) -%}
          {%- set warn = ${builtins.toJSON (accentStyle "var(--warning-color)").card_mod.style} -%}
          {%- set bad = ${builtins.toJSON (accentStyle "var(--error-color)").card_mod.style} -%}
          {%- if ok -%}
            {%- set title = 'Commute nap' if session.kind == 'nap' else 'Commute alarm' -%}
            {%- if raw == 'snoozed' -%}
              {%- set until = epoch(state_attr(s, 'snooze_until')) | float(-1) -%}
              {%- set detail = ('Snoozed until ' ~ until | timestamp_custom('%-I:%M %p')) if until > 0 else 'Snoozed' -%}
              {%- set color, icon = 'blue', 'mdi:alarm-snooze' -%}
            {%- elif running -%}
              {%- set detail = 'Ringing' -%}
              {%- set color, icon = 'orange', 'mdi:alarm-light' -%}
            {%- elif state_attr(s, 'audio_failed') is sameas true or (ring is mapping and ring.get('playback') == 'failed') -%}
              {%- set detail = 'Sound failed — check the desktop' -%}
              {%- set color, icon = 'red', 'mdi:volume-off' -%}
            {%- elif ring is mapping and ring.get('playback') == 'starting' -%}
              {%- set detail = 'Starting…' -%}
              {%- set color, icon = 'orange', 'mdi:alarm' -%}
            {%- else -%}
              {%- set detail = 'Not playing' -%}
              {%- set color, icon = 'grey', 'mdi:alarm' -%}
            {%- endif -%}
            {%- if phase == 'window' -%}
              {%- set detail = detail ~ ' · leave by ' ~ (sd | timestamp_custom('%-I:%M %p')) -%}
            {%- elif phase == 'final' -%}
              {%- set detail = detail ~ ' · leave time reached' -%}
            {%- endif -%}
            {%- set ns = namespace(cards=[dict(quiet, type='custom:mushroom-template-card',
                  entity=s, primary=title, secondary=detail, icon=icon, icon_color=color,
                  card_mod=dict(style=(bad if color == 'red' else warn)))]) -%}
            {%- if phase == 'final' -%}
              {%- set ns.cards = ns.cards + [dict(quiet, type='custom:mushroom-template-card',
                    primary='Dismiss at desktop', secondary='Stop and snooze are off after leave time',
                    icon='mdi:monitor', icon_color='orange')] -%}
            {%- elif phase == 'window' and running -%}
              {%- set ns.cards = ns.cards + [dict(type='button', name=('Snooze ${toString commuteAlarm.windowSnoozeMinutes} min'
                    if sd - sw == ${
                      toString (commuteAlarm.firstAlarmLeadMinutes * 60)
                    } else 'Snooze'), icon='mdi:alarm-snooze',
                    tap_action=dict(action='perform-action', perform_action='script.commute_alarm_reconcile',
                                    data=dict(request='CC_SNOOZE:' ~ session.id ~ ':' ~ ring.id ~ ':window')),
                    hold_action=dict(action='none'), double_tap_action=dict(action='none'))] -%}
            {%- elif phase == 'legacy' and running -%}
              {%- set ns.cards = ns.cards + [dict(type='grid', columns=2, square=false,
                    cards=[stop, dict(snooze, name='Snooze 9 min')])] -%}
            {%- elif phase == 'legacy' and raw == 'snoozed' -%}
              {%- set ns.cards = ns.cards + [stop] -%}
            {%- endif -%}
            {{ ns.cards }}
          {%- elif raw in ['ringing', 'snoozed']
               or states('input_select.commute_alarm_state') in ['ringing', 'snoozed'] -%}
            {#- Display only: the legacy mirror never unlocks a control. -#}
            {{ [dict(quiet, type='custom:mushroom-template-card', entity=s,
                 primary='Commute alarm', secondary='Status unknown — check the desktop',
                 icon='mdi:alarm-off', icon_color='red', card_mod=dict(style=bad))] }}
          {%- else -%}
            []
          {%- endif -%}
        '';
      };

      # Per-person presence tile (vertical avatar) in the member's accent colour.
      personCard =
        entity: color:
        {
          type = "custom:mushroom-person-card";
          inherit entity;
          primary_info = "state";
          secondary_info = "last-changed";
          icon_type = "entity-picture";
          layout = "horizontal";
        }
        // (accentStyle color);

      # Date + time chip for the top badge row (replaces the old greeting card,
      # so it no longer pushes the people columns down). Time-aware icon kept.
      dateTimeBadge = {
        type = "custom:mushroom-template-badge";
        content = "{{ now().strftime('%a %-d %b · %-I:%M %p') }}";
        icon = "{% set h = now().hour %}{{ 'mdi:weather-sunset-up' if h < 8 else 'mdi:weather-sunny' if h < 18 else 'mdi:weather-night' }}";
        color = "{% set h = now().hour %}{{ 'amber' if h < 18 else 'deep-purple' }}";
      };

      # Glanceable meds toggle: green check when taken, amber prompt otherwise.
      medToggle = entity: label: icon: {
        type = "custom:mushroom-template-card";
        inherit entity;
        primary = label;
        secondary = "{{ 'Taken' if is_state('${entity}', 'on') else 'Not taken' }}";
        icon = "{{ 'mdi:check-circle' if is_state('${entity}', 'on') else '${icon}' }}";
        icon_color = "{{ 'green' if is_state('${entity}', 'on') else 'orange' }}";
        tap_action.action = "toggle";
      };

      # ── Finn-only cards ───────────────────────────────────────────────────
      # These live on the separate Finn dashboard (nixos-finn), not the shared
      # iPad kiosk: a pending-meds alert, Finn's chore to-do list, the personal
      # fridge-nudges banner, and the vacuum/humidifier consumable warning chips
      # (the upkeep work is now ChoreOps chores assigned to specific people, so
      # it's off the shared view).

      # Personal reminder banner: bulleted nudges from sensor.fridge_nudges,
      # hidden entirely when there's nothing to say. Amber accent + glowing
      # bullets so it reads as a soft prompt rather than an alert.
      nudgesCard = {
        type = "markdown";
        content = ''
          {% set lines = state_attr('sensor.fridge_nudges', 'lines') or [] %}{% if lines %}{% for line in lines %}- {{ line }}
          {% endfor %}{% endif %}'';
        visibility = [
          {
            condition = "state";
            entity = "sensor.fridge_nudges";
            state_not = [
              ""
              "unknown"
              "unavailable"
            ];
          }
        ];
        card_mod.style = {
          "." = ''
            ha-card {   background: linear-gradient(135deg, rgba(245,158,11,0.10), rgba(245,158,11,0.02)) !important;   border-radius: 16px !important;   border: none !important;   border-left: 4px solid var(--warning-color, #f59e0b) !important;   box-shadow: 0 2px 10px rgba(0,0,0,0.06) !important; }
          '';
          "ha-markdown$" = ''
            .markdown-body { padding: 2px 6px; } ul { padding-left: 0; margin: 0; list-style: none; } li {   font-size: 1.25em;   font-weight: 500;   line-height: 1.45;   padding: 8px 4px 8px 32px;   position: relative;   letter-spacing: -0.005em;   border-bottom: 1px solid rgba(245,158,11,0.12); } li:last-child { border-bottom: none; } li::before {   content: "";   position: absolute;   left: 8px;   top: 0.85em;   width: 10px;   height: 10px;   border-radius: 50%;   background: var(--warning-color, #f59e0b);   box-shadow: 0 0 10px rgba(245,158,11,0.5); }
          '';
        };
      };

      medsCard = {
        type = "conditional";
        conditions = [
          {
            entity = "binary_sensor.meds_needed";
            state = "on";
          }
        ];
        card = {
          type = "markdown";
          card_mod.style = {
            "." = ''
              ha-card {
                background: linear-gradient(135deg, #c62828 0%, #b71c1c 100%);
                color: #fff;
                --card-primary-text-color: #fff;
                --card-secondary-text-color: rgba(255, 255, 255, 0.85);
                --ha-card-border-radius: 16px;
                padding: 20px 24px;
                font-size: 1.3em;
                border: 2px solid rgba(255, 255, 255, 0.15);
                box-shadow: 0 8px 32px rgba(183, 28, 28, 0.4);
              }
            '';
            "ha-markdown$" = ''
              .markdown-body h2 { margin: 0 0 8px 0; }
              .markdown-body p { margin: 0; }
            '';
          };
          content = ''
            {% set morning = state_attr('binary_sensor.meds_needed', 'morning_pending') %}
            {% set night   = state_attr('binary_sensor.meds_needed', 'night_pending') %}
            {% if morning and night %}
            ## <ha-icon icon="mdi:alert-circle"></ha-icon> Morning & Night Meds
            **Both** still need to be taken today.
            {% elif morning %}
            ## <ha-icon icon="mdi:alert-circle"></ha-icon> Morning Meds
            Not taken yet today.
            {% elif night %}
            ## <ha-icon icon="mdi:alert-circle"></ha-icon> Night Meds
            Not taken yet tonight.
            {% endif %}
          '';
        };
      };

      consumableChips = {
        type = "custom:auto-entities";
        card_param = "chips";
        show_empty = false;
        card = {
          type = "custom:mushroom-chips-card";
          alignment = "start";
        };
        filter.template = ''
          [
          {%- set entries = [
            ('sensor.vaccum_filter_remaining', 'Filter', 'mdi:air-filter'),
            ('sensor.vaccum_rolling_brush_remaining', 'Roller', 'mdi:rotate-3d-variant'),
            ('sensor.vaccum_side_brush_remaining', 'Side brush', 'mdi:fan'),
            ('sensor.vaccum_mopping_cloth_remaining', 'Mop', 'mdi:waves'),
            ('sensor.vaccum_sensor_remaining', 'Sensors', 'mdi:eye-outline'),
            ('sensor.vaccum_cleaning_tray_remaining', 'Tray', 'mdi:wiper'),
          ] -%}
          {%- for s, label, icon in entries -%}
            {%- set t = state_attr(s, 'total_life_hours') | float(0) -%}
            {%- if t > 0 -%}
              {%- set pct = (states(s) | float(0) / t * 100) | int -%}
              {%- if pct < 20 -%}
                {'entity': '{{ s }}', 'type': 'template', 'icon': '{{ icon }}', 'icon_color': 'orange', 'content': '{{ label }} {{ pct }}%', 'tap_action': {'action': 'navigate', 'navigation_path': '/nixos-home/cleaning?kiosk'}},
              {%- endif -%}
            {%- endif -%}
          {%- endfor -%}
          {%- set sponge = states('sensor.humidifier_filter_lifetime') | float(100) -%}
          {%- if sponge < 30 -%}
            {'entity': 'sensor.humidifier_filter_lifetime', 'type': 'template', 'icon': 'mdi:air-filter', 'icon_color': 'orange', 'content': 'Sponge {{ sponge | int }}%', 'tap_action': {'action': 'navigate', 'navigation_path': '/nixos-home/cleaning?kiosk'}},
          {%- endif -%}
          {%- if is_state('binary_sensor.humidifier_low_water', 'on') -%}
            {'entity': 'binary_sensor.humidifier_low_water', 'type': 'template', 'icon': 'mdi:water-alert', 'icon_color': 'red', 'content': 'Tank empty', 'tap_action': {'action': 'navigate', 'navigation_path': '/nixos-home/cleaning?kiosk'}},
          {%- endif -%}
          {%- set err = states('sensor.vaccum_error_message') | string -%}
          {%- if err and err | length > 0 and err != 'unknown' and err != 'unavailable' -%}
            {'entity': 'sensor.vaccum_error_message', 'type': 'template', 'icon': 'mdi:robot-vacuum-alert', 'icon_color': 'red', 'content': '{{ err }}', 'tap_action': {'action': 'navigate', 'navigation_path': '/nixos-home/cleaning?kiosk'}}
          {%- endif -%}
          ]
        '';
      };

      choresTodo = {
        display_order = "duedate_asc";
        type = "todo-list";
        entity = "todo.chores";
        hide_create = false;
        hide_completed = true;
        hide_section_headers = true;
      };

      # ── ChoreOps (shared household) ───────────────────────────────────────
      # ChoreOps runs the apartment's shared chores + points. The actionable
      # claim/approve UI lives on the integration's own auto-managed `cod-chores`
      # storage dashboard (per-person pages, kept in sync by the integration and
      # built from custom:button-card + custom:auto-entities — both already in
      # customLovelaceModules, so it renders under this host's yaml resource mode).
      # The shared kitchen view carries only a glanceable standings + what's-due
      # summary that taps through to that dashboard.

      # One roommate's standing: points balance + how many chores are due/overdue
      # right now, tinted red when anything is overdue. Taps into that person's
      # page on cod-chores to claim/complete.
      leaderCard =
        user: name: color:
        {
          type = "custom:mushroom-template-card";
          primary = name;
          secondary = "{{ states('sensor.${user}_choreops_points') | int(0) }} pts · {% set d = (state_attr('sensor.${user}_choreops_chores', 'chore_stat_current_due_today') | int(0)) + (state_attr('sensor.${user}_choreops_chores', 'chore_stat_current_overdue') | int(0)) %}{{ (d ~ ' to do') if d > 0 else 'all done' }}";
          icon = "mdi:star-circle";
          icon_color = "{% set o = state_attr('sensor.${user}_choreops_chores', 'chore_stat_current_overdue') | int(0) %}{{ 'red' if o > 0 else '${color}' }}";
          badge_icon = "{% set o = state_attr('sensor.${user}_choreops_chores', 'chore_stat_current_overdue') | int(0) %}{{ 'mdi:alert-circle' if o > 0 else '' }}";
          badge_color = "red";
          # No ?kiosk: the auto-managed cod-chores dashboard is left untouched, so
          # we rely on HA's own chrome (sidebar + per-person view tabs) there for
          # claim/approve, switching roommates, and getting back to Home.
          tap_action = {
            action = "navigate";
            navigation_path = "/cod-chores/${user}";
          };
        }
        // (accentStyle color);

      # "Needs doing" chips: every chore that needs doing TODAY — overdue or
      # due today — deduped by chore name across the household (one chip per chore,
      # first matching per-person status sensor wins). "Due today" is gated on the
      # sensor's own due_date (local date <= today): a chore that's merely pending
      # but not due for days/weeks (or has no deadline at all, due_date null) is
      # left off, so the strip matches the leaderboard's due_today+overdue "to do"
      # count rather than listing the whole backlog. Solo chores are labelled +
      # colour-coded by owner (the per-person accent scheme, keyed off the sensor's
      # user_name); shared chores (assigned_user_names > 1) read "· Everyone" in
      # neutral grey rather than collapsing onto whichever assignee sorts first. Each TAPS TO COMPLETE
      # it — pressing the chore's own per-owner button (claim if present, else
      # approve), exactly the button.press action ChoreOps's own cod-chores card
      # fires, so the chore is marked done + points awarded to the current owner.
      # A confirmation guards against accidental taps on the shared kiosk. Only
      # chores that expose a button are listed; hidden entirely when none remain.
      needsDoingChips = {
        type = "custom:auto-entities";
        card_param = "chips";
        show_empty = false;
        card = {
          type = "custom:mushroom-chips-card";
          alignment = "start";
        };
        filter.template = ''
          {%- set colors = {'Finn': '#f97316', 'Ciara': '#10b981', 'Holland': '#a855f7'} -%}
          {%- set today = now().date() -%}
          {%- set ns = namespace(chips=[], seen=[]) -%}
          {%- for s in states.sensor | selectattr('entity_id', 'search', '_choreops_chore_status_') -%}
            {%- set cn = s.attributes.chore_name | default("") -%}
            {%- set btn = s.attributes.claim_button_eid or s.attributes.approve_button_eid -%}
            {%- set dd = s.attributes.due_date -%}
            {%- set due_today = dd and (dd | as_datetime | as_local).date() <= today -%}
            {%- if s.state in ['pending', 'overdue'] and due_today and cn and btn and cn not in ns.seen -%}
              {%- set ns.seen = ns.seen + [cn] -%}
              {%- set assignees = s.attributes.assigned_user_names | default([]) -%}
              {%- set shared = assignees | length > 1 -%}
              {%- set owner = s.attributes.user_name | default("") -%}
              {%- set label = 'Everyone' if shared else owner -%}
              {%- set chip_color = 'grey' if shared else colors.get(owner, 'grey') -%}
              {%- set chip = {
                'type': 'template',
                'icon': s.attributes.icon | default('mdi:checkbox-marked-circle-outline'),
                'icon_color': chip_color,
                'content': (cn ~ (' · ' ~ label if label else "")),
                'tap_action': {
                  'action': 'perform-action',
                  'perform_action': 'button.press',
                  'target': {'entity_id': btn},
                  'confirmation': {'text': ('Complete ' ~ cn ~ (' for ' ~ label if label else "") ~ '?')}
                }
              } -%}
              {%- set ns.chips = ns.chips + [chip] -%}
            {%- endif -%}
          {%- endfor -%}
          {{ ns.chips[:12] | tojson }}
        '';
      };

      # Combined "today" agenda across the residents' calendars + the shared
      # household calendar. Same atomic-calendar-revive polish as calendarToday
      # but multi-entity, with the calendar name shown so events read as "whose".
      sharedAgenda = entities: accent: {
        type = "custom:atomic-calendar-revive";
        name = "Today";
        maxDaysToShow = 1;
        maxEventCount = 12;
        showLoader = false;
        showDate = false;
        showLocation = false;
        showCalendarName = true;
        showNoEventsForToday = true;
        hideFinishedEvents = true;
        disableEventLink = true;
        compactMode = true;
        hoursOnSameLine = true;
        eventDateFormat = "ddd MMM D";
        language = "en";
        showColors = true;
        showCurrentEventLine = true;
        showProgressBar = true;
        dimFinishedEvents = true;
        showRelativeTime = true;
        eventTitleSize = 95;
        timeSize = 78;
        defaultColor = "var(--primary-text-color)";
        inherit entities;
        tap_action = {
          action = "navigate";
          navigation_path = "/nixos-home/week?kiosk";
        };
        card_mod.style = ''
          ha-card {
            border-radius: 18px !important;
            border: none !important;
            border-left: 4px solid ${accent} !important;
            box-shadow: 0 2px 12px rgba(0, 0, 0, 0.07) !important;
            padding: 2px 14px 10px !important;
          }
          .event-right { row-gap: 3px !important; }
          .event-right-top,
          .event-right-bottom { line-height: 1.2 !important; }
        '';
      };

      homeView = {
        type = "sections";
        title = "Home";
        path = "home";
        max_columns = 4;

        badges = [
          dateTimeBadge
          {
            type = "entity";
            entity = "sensor.humidifier_humidity";
            name = "Humidity";
            show_state = true;
            show_name = true;
            show_icon = true;
          }
          {
            type = "entity";
            entity = "sensor.openweathermap_temperature";
            name = "Outside";
            show_state = true;
            show_name = true;
            show_icon = true;
          }
          subwayBadge
          {
            type = "entity";
            entity = "sensor.openweathermap_peak_rain_chance_12h";
            show_state = true;
            show_name = false;
            show_icon = true;
            visibility = [
              {
                condition = "numeric_state";
                entity = "sensor.openweathermap_peak_rain_chance_12h";
                above = 0;
              }
            ];
          }
          {
            type = "entity";
            entity = "sensor.openweathermap_uv_index";
            name = "UV";
            show_state = true;
            show_name = true;
            show_icon = true;
            visibility = [
              {
                condition = "numeric_state";
                entity = "sensor.openweathermap_uv_index";
                above = 5;
              }
            ];
          }
        ];

        sections = [
          # ── Today: who's home + the shared agenda + today's chores ────────
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Today";
                heading_style = "title";
                icon = "mdi:account-group";
                badges = [
                  {
                    type = "entity";
                    show_state = true;
                    show_icon = true;
                    entity = "sensor.nougat_battery_level";
                    color = "state";
                  }
                  {
                    type = "entity";
                    show_state = true;
                    show_icon = true;
                    entity = "sensor.ciaras_iphone_battery_level";
                    color = "state";
                  }
                ];
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (personCard "person.finn" "#f97316")
                  (personCard "person.ciara" "#10b981")
                  (personCard "person.holland" "#a855f7")
                ];
              }
              (sharedAgenda [
                {
                  entity = "calendar.finn";
                  color = "#f97316";
                }
                {
                  entity = "calendar.ciara";
                  color = "#10b981";
                }
                {
                  entity = "calendar.holland";
                  color = "#a855f7";
                }
              ] "#64748b")

              # ── Household: chore standings + tap-to-complete ───────────────
              # Folded into the Today column on purpose: these chores are due
              # TODAY, so they belong directly under the day's agenda rather than
              # floating in their own auto-placed column. A points leaderboard
              # (each taps to that person's cod-chores page) sits above a "needs
              # doing" strip whose chips complete the chore inline on tap.
              {
                type = "heading";
                heading = "Household";
                heading_style = "title";
                icon = "mdi:trophy";
              }
              {
                type = "grid";
                columns = 3;
                square = false;
                cards = [
                  (leaderCard "finn" "Finn" "#f97316")
                  (leaderCard "ciara" "Ciara" "#10b981")
                  (leaderCard "holland" "Holland" "#a855f7")
                ];
              }
              {
                type = "heading";
                heading = "Needs doing";
                heading_style = "subtitle";
                icon = "mdi:clipboard-list-outline";
              }
              needsDoingChips
              {
                type = "custom:mushroom-chips-card";
                alignment = "start";
                chips = [
                  {
                    type = "template";
                    icon = "mdi:clipboard-check-multiple-outline";
                    icon_color = "teal";
                    content = "All chores";
                    tap_action = {
                      action = "navigate";
                      navigation_path = "/cod-chores";
                    };
                  }
                ];
              }

              # ── Shopping list ──────────────────────────────────────────────
              # Lives in the left column rather than the Home column so it sits
              # next to the day's agenda — it's a "what do we need today" item,
              # not a house control.
              {
                type = "heading";
                heading = "Shopping list";
                heading_style = "subtitle";
                icon = "mdi:cart-outline";
              }
              {
                display_order = "none";
                type = "todo-list";
                entity = "todo.foodtown";
                hide_completed = true;
                hide_section_headers = true;
              }
            ];
          }

          # ── Home: quick toggles, media, weather, subway, cleaning, lights ─
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Home";
                heading_style = "title";
                badges = [
                  {
                    type = "entity";
                    entity = "vacuum.vaccum";
                    color = "state";
                    show_state = true;
                  }
                ];
              }
              {
                type = "custom:mushroom-chips-card";
                alignment = "end";
                chips = [
                  {
                    type = "template";
                    icon = "mdi:calendar-week";
                    icon_color = "blue";
                    content = "Week";
                    tap_action = {
                      action = "navigate";
                      navigation_path = "/nixos-home/week?kiosk";
                    };
                  }
                  {
                    type = "template";
                    entity = "input_boolean.guest_mode";
                    icon = "mdi:account-group";
                    icon_color = "{{ 'indigo' if is_state('input_boolean.guest_mode', 'on') else 'disabled' }}";
                    content = "Guest · {{ 'On' if is_state('input_boolean.guest_mode', 'on') else 'Off' }}";
                    tap_action.action = "toggle";
                  }
                  {
                    type = "template";
                    entity = "input_boolean.welcome_home_lights_enabled";
                    icon = "mdi:home-import-outline";
                    icon_color = "{{ 'amber' if is_state('input_boolean.welcome_home_lights_enabled', 'on') else 'disabled' }}";
                    content = "Welcome · {{ 'On' if is_state('input_boolean.welcome_home_lights_enabled', 'on') else 'Off' }}";
                    tap_action.action = "toggle";
                  }
                  {
                    type = "template";
                    entity = "input_boolean.vacuum_auto_skip_today";
                    icon = "mdi:robot-vacuum-off";
                    icon_color = "{{ 'red' if is_state('input_boolean.vacuum_auto_skip_today', 'on') else 'disabled' }}";
                    content = "Skip vac · {{ 'On' if is_state('input_boolean.vacuum_auto_skip_today', 'on') else 'Off' }}";
                    tap_action.action = "toggle";
                  }
                  {
                    type = "template";
                    entity = "input_boolean.living_room_appletv_dim_enabled";
                    icon = "mdi:television-shimmer";
                    icon_color = "{{ 'purple' if is_state('input_boolean.living_room_appletv_dim_enabled', 'on') else 'disabled' }}";
                    content = "TV dim · {{ 'On' if is_state('input_boolean.living_room_appletv_dim_enabled', 'on') else 'Off' }}";
                    tap_action.action = "toggle";
                  }
                  {
                    type = "template";
                    icon = "mdi:cart";
                    icon_color = "teal";
                    content = "Reorder";
                    tap_action = {
                      action = "navigate";
                      navigation_path = "/nixos-reorder/reorder?kiosk";
                    };
                  }
                ];
              }
              {
                type = "media-control";
                entity = "media_player.living_room";
                grid_options = {
                  columns = 12;
                  rows = "auto";
                };
                visibility = [
                  {
                    condition = "state";
                    entity = "media_player.living_room";
                    state = [
                      "playing"
                      "paused"
                    ];
                  }
                ];
              }
              {
                type = "custom:clock-weather-card";
                entity = "weather.openweathermap";
              }
              subwayCard
              {
                type = "tile";
                entity = "vacuum.vaccum";
                name = "Vacuum";
                features_position = "bottom";
                features = [
                  {
                    type = "vacuum-commands";
                    commands = [
                      "start_pause"
                      "return_home"
                      "locate"
                    ];
                  }
                ];
                hold_action = {
                  action = "navigate";
                  navigation_path = "/nixos-home/cleaning?kiosk";
                };
              }
              {
                type = "tile";
                entity = "humidifier.humidifier";
                name = "Humidifier";
                features_position = "bottom";
                features = [ { type = "target-humidity"; } ];
              }
              {
                type = "custom:mini-graph-card";
                name = "Inside 24h";
                entities = [
                  {
                    entity = "sensor.humidifier_humidity";
                    name = "Humidity";
                    color = "#3b82f6";
                  }
                  {
                    entity = "sensor.humidifier_temperature";
                    name = "Temp";
                    color = "#f59e0b";
                    y_axis = "secondary";
                    show_state = true;
                  }
                ];
                hours_to_show = 24;
                points_per_hour = 2;
                line_width = 2;
                height = 90;
                show = {
                  name = true;
                  icon = false;
                  state = true;
                  legend = false;
                  extrema = false;
                  labels = false;
                  labels_secondary = false;
                  fill = "fade";
                };
                animate = false;
                smoothing = true;
              }
              {
                type = "heading";
                heading = "Lights";
                heading_style = "subtitle";
                icon = "mdi:lightbulb-multiple-outline";
              }
              {
                type = "custom:mushroom-chips-card";
                alignment = "center";
                chips = [
                  {
                    type = "template";
                    icon = "mdi:lightbulb-off";
                    icon_color = "disabled";
                    content = "All off";
                    tap_action = {
                      action = "perform-action";
                    }
                    // (
                      if bedroomLighting then
                        { perform_action = "script.bedroom_lighting_all_off"; }
                      else
                        {
                          perform_action = "light.turn_off";
                          target.entity_id = "all";
                        }
                    );
                  }
                  {
                    type = "entity";
                    entity = "scene.living_room_bright";
                    content_info = "name";
                    name = "Bright";
                    icon = "mdi:weather-sunny";
                    icon_color = "amber";
                    tap_action = {
                      action = "perform-action";
                      perform_action = "scene.turn_on";
                      target.entity_id = "scene.living_room_bright";
                    };
                  }
                  {
                    type = "entity";
                    entity = "scene.living_room_soho";
                    content_info = "name";
                    name = "Soho";
                    icon = "mdi:lamp";
                    icon_color = "deep-orange";
                    tap_action = {
                      action = "perform-action";
                      perform_action = "scene.turn_on";
                      target.entity_id = "scene.living_room_soho";
                    };
                  }
                  {
                    type = "entity";
                    entity = "scene.living_room_relax";
                    content_info = "name";
                    name = "Relax";
                    icon = "mdi:sofa";
                    icon_color = "orange";
                    tap_action = {
                      action = "perform-action";
                      perform_action = "scene.turn_on";
                      target.entity_id = "scene.living_room_relax";
                    };
                  }
                  {
                    type = "entity";
                    entity = "scene.living_room_nightlight";
                    content_info = "name";
                    name = "Night";
                    icon = "mdi:weather-night";
                    icon_color = "indigo";
                    tap_action = {
                      action = "perform-action";
                      perform_action = "scene.turn_on";
                      target.entity_id = "scene.living_room_nightlight";
                    };
                  }
                  {
                    type = "template";
                    icon = "mdi:dots-horizontal";
                    icon_color = "grey";
                    content = "More";
                    tap_action = {
                      action = "navigate";
                      navigation_path = "/nixos-home/lights?kiosk";
                    };
                  }
                ];
              }
            ];
          }
        ];
      };

      # ── Cleaning sub-view (vacuum control + consumable upkeep) ────────────
      cleaningView = {
        type = "sections";
        title = "Cleaning";
        icon = "mdi:robot-vacuum-variant";
        path = "cleaning";
        max_columns = 4;
        sections = [
          {
            type = "grid";
            cards = [
              backChip
              {
                type = "heading";
                heading = "Vacuum";
                heading_style = "title";
                icon = "mdi:robot-vacuum-variant";
                badges = [
                  {
                    type = "entity";
                    entity = "vacuum.vaccum";
                    color = "state";
                    show_state = true;
                  }
                  {
                    type = "entity";
                    entity = "sensor.vaccum_battery";
                    color = "state";
                  }
                ];
              }
              {
                type = "tile";
                entity = "vacuum.vaccum";
                name = "Vacuum";
                features_position = "bottom";
                features = [
                  {
                    type = "vacuum-commands";
                    commands = [
                      "start_pause"
                      "return_home"
                      "locate"
                      "stop"
                    ];
                  }
                ];
                grid_options = {
                  columns = 12;
                  rows = "auto";
                };
              }
              {
                type = "heading";
                heading = "Clean a room";
                heading_style = "subtitle";
                icon = "mdi:home-search";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (roomCard "Living Room" "mdi:sofa" "blue" "living_room")
                  (roomCard "Kitchen" "mdi:stove" "red" "kitchen")
                  (roomCard "Bedroom" "mdi:bed" "purple" "bedroom")
                  (roomCard "Office" "mdi:office-building" "amber" "office")
                ];
              }
              {
                type = "heading";
                heading = "Schedule";
                heading_style = "subtitle";
                icon = "mdi:calendar-clock";
              }
              {
                type = "tile";
                entity = "input_boolean.vacuum_auto_skip_today";
                name = "Skip today";
                grid_options = {
                  columns = 6;
                  rows = "auto";
                };
              }
              {
                type = "custom:mushroom-template-card";
                primary = "Last auto-run";
                secondary = "{% set t = states('input_datetime.vacuum_last_auto_run') %}{% if t == '2020-01-01 00:00:00' %}Never{% else %}{{ (t | as_datetime).strftime('%a %b %d %H:%M') }}{% endif %}";
                icon = "mdi:history";
                icon_color = "grey";
              }
            ];
          }
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Vacuum upkeep";
                heading_style = "title";
                icon = "mdi:wrench";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (gauge {
                    entity = "sensor.vaccum_battery";
                    name = "Battery";
                    min = 0;
                    max = 100;
                    severity = {
                      green = 50;
                      yellow = 20;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_water_level";
                    name = "Water";
                    min = 0;
                    max = 100;
                    severity = {
                      green = 50;
                      yellow = 20;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_filter_remaining";
                    name = "Filter";
                    unit = "h";
                    min = 0;
                    max = 360;
                    severity = {
                      green = 180;
                      yellow = 72;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_rolling_brush_remaining";
                    name = "Roller";
                    unit = "h";
                    min = 0;
                    max = 360;
                    severity = {
                      green = 180;
                      yellow = 72;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_side_brush_remaining";
                    name = "Side brush";
                    unit = "h";
                    min = 0;
                    max = 180;
                    severity = {
                      green = 90;
                      yellow = 36;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_mopping_cloth_remaining";
                    name = "Mop";
                    unit = "h";
                    min = 0;
                    max = 180;
                    severity = {
                      green = 90;
                      yellow = 36;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_sensor_remaining";
                    name = "Sensors";
                    unit = "h";
                    min = 0;
                    max = 60;
                    severity = {
                      green = 30;
                      yellow = 12;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.vaccum_cleaning_tray_remaining";
                    name = "Tray";
                    unit = "h";
                    min = 0;
                    max = 30;
                    severity = {
                      green = 15;
                      yellow = 6;
                      red = 0;
                    };
                  })
                ];
              }
              {
                type = "heading";
                heading = "Humidifier";
                heading_style = "title";
                icon = "mdi:air-humidifier";
              }
              {
                type = "tile";
                entity = "humidifier.humidifier";
                name = "Humidifier";
                features_position = "bottom";
                features = [ { type = "target-humidity"; } ];
                grid_options = {
                  columns = 12;
                  rows = "auto";
                };
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (gauge {
                    entity = "sensor.humidifier_filter_lifetime";
                    name = "Sponge";
                    unit = "%";
                    min = 0;
                    max = 100;
                    severity = {
                      green = 50;
                      yellow = 20;
                      red = 0;
                    };
                  })
                  (gauge {
                    entity = "sensor.humidifier_humidity";
                    name = "Humidity";
                    unit = "%";
                    min = 30;
                    max = 80;
                  })
                ];
              }
              {
                type = "tile";
                entity = "binary_sensor.humidifier_low_water";
                name = "Tank water";
                grid_options = {
                  columns = 6;
                  rows = "auto";
                };
              }
              {
                type = "tile";
                entity = "binary_sensor.humidifier_water_tank_lifted";
                name = "Tank seated";
                grid_options = {
                  columns = 6;
                  rows = "auto";
                };
              }
            ];
          }
        ];
      };

      # ── Lights sub-view (bulbs, living-room scenes, fairy lights) ─────────
      lightsView = {
        type = "sections";
        title = "Lights";
        icon = "mdi:lightbulb-multiple";
        path = "lights";
        max_columns = 4;
        sections = [
          {
            type = "grid";
            cards = [
              backChip
              {
                type = "heading";
                heading = "Bulbs";
                heading_style = "title";
                icon = "mdi:lightbulb-group";
              }
              {
                type = "heading";
                heading = "Living Room";
                heading_style = "subtitle";
                icon = "mdi:sofa-outline";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (lightCard {
                    entity = "light.living_room";
                    name = "Living Room";
                    icon = "mdi:sofa-outline";
                    useLightColor = true;
                    colorTemp = true;
                    color = true;
                    collapsible = false;
                  })
                  (lightCard {
                    entity = "light.smart_led_bulb_2";
                    name = "Corner Lamp";
                    icon = "mdi:floor-lamp";
                    useLightColor = true;
                  })
                ];
              }
              {
                type = "heading";
                heading = "Bedroom";
                heading_style = "subtitle";
                icon = "mdi:bed";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (lightCard {
                    entity = "light.smart_led_bulb";
                    name = "Bedside";
                    icon = "mdi:bed-outline";
                    useLightColor = true;
                  })
                  (lightCard {
                    entity = "light.bedroom_overhead";
                    name = "Overhead";
                    icon = "mdi:ceiling-light-outline";
                  })
                ]
                ++ lib.optionals bedroomLighting [
                  (bedroomSceneCard "Day" "mdi:weather-sunny" "amber" "day")
                  (bedroomSceneCard "Night" "mdi:weather-night" "indigo" "night")
                ];
              }
              {
                type = "heading";
                heading = "Office";
                heading_style = "subtitle";
                icon = "mdi:office-building";
              }
              (lightCard {
                entity = "light.bedroom_overhead_2";
                name = "Overhead";
                icon = "mdi:ceiling-light-outline";
              })
            ];
          }
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Living Room Scenes";
                heading_style = "title";
                icon = "mdi:palette";
              }
              {
                type = "heading";
                heading = "Bright";
                heading_style = "subtitle";
                icon = "mdi:weather-sunny";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (sceneCard "Bright" "mdi:weather-sunny" "amber" "scene.living_room_bright")
                  (sceneCard "Energize" "mdi:lightning-bolt" "yellow" "scene.living_room_energize")
                  (sceneCard "Concentrate" "mdi:brain" "cyan" "scene.living_room_concentrate")
                  (sceneCard "Natural" "mdi:white-balance-sunny" "white" "scene.living_room_natural_light")
                ];
              }
              {
                type = "heading";
                heading = "Warm";
                heading_style = "subtitle";
                icon = "mdi:lamp";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (sceneCard "Soho" "mdi:lamp" "deep-orange" "scene.living_room_soho")
                  (sceneCard "Read" "mdi:book-open-variant" "orange" "scene.living_room_read")
                  (sceneCard "Relax" "mdi:sofa" "orange" "scene.living_room_relax")
                  (sceneCard "Candle" "mdi:candle" "deep-orange" "scene.living_room_corner_candle")
                  (sceneCard "Fireplace" "mdi:fireplace" "red" "scene.living_room_fireplace")
                ];
              }
              {
                type = "heading";
                heading = "Dim & Sleep";
                heading_style = "subtitle";
                icon = "mdi:weather-night";
              }
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (sceneCard "Rest" "mdi:bed-outline" "purple" "scene.living_room_rest")
                  (sceneCard "Night" "mdi:weather-night" "indigo" "scene.living_room_nightlight")
                  (sceneCard "Moonlight" "mdi:moon-waning-crescent" "indigo" "scene.living_room_moonlight")
                ];
              }
            ];
          }
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Fairy Lights";
                heading_style = "title";
                icon = "mdi:string-lights";
              }
              (lightCard {
                entity = "light.fairy_lights";
                name = "Fairy";
                icon = "mdi:string-lights";
                useLightColor = true;
                color = true;
                collapsible = false;
              })
              {
                type = "tile";
                entity = "select.fairy_lights_preset";
                name = "Preset";
                icon = "mdi:palette-swatch";
                features_position = "bottom";
                features = [ { type = "select-options"; } ];
              }
            ];
          }
        ];
      };

      # ── Week sub-view (two-week multi-person planner) ─────────────────────
      weekView = {
        type = "sections";
        title = "Week";
        icon = "mdi:calendar-week";
        path = "week";
        max_columns = 2;
        sections = [
          {
            type = "grid";
            column_span = 2;
            cards = [
              backChip
              {
                type = "custom:atomic-calendar-revive";
                name = "Two Weeks";
                maxDaysToShow = 2;
                maxEventCount = 40;
                softLimit = 5;
                showLoader = false;
                disableEventLink = true;
                showCalendarName = true;
                showNoEventsForToday = true;
                hideFinishedEvents = true;
                defaultMode = "Planner";
                eventDateFormat = "ddd MMM D";
                hideDuplicates = true;
                showMultiDay = true;
                showMultiDayEventParts = true;
                titleLength = 60;
                plannerRollingWeek = true;
                compactMode = true;
                showTimeRemaining = false;
                hoursOnSameLine = true;
                showColors = true;
                dimFinishedEvents = true;
                eventTitleSize = 95;
                timeSize = 80;
                language = "en";
                entities = [
                  {
                    entity = "calendar.finn";
                    name = "Finn";
                    color = "#f97316";
                  }
                  {
                    entity = "calendar.ciara";
                    name = "Ciara";
                    color = "#10b981";
                  }
                  {
                    entity = "calendar.holland";
                    name = "Holland";
                    color = "#a855f7";
                  }
                ];
                grid_options.columns = "full";
              }
            ];
          }
        ];
      };

      # ── Finn dashboard (private; phone/sidebar, NOT on the shared kiosk) ──
      # Holds the items split out of the shared home view: a pending-meds alert
      # with quick "taken" toggles, the vacuum/humidifier consumable warning
      # chips (now ChoreOps chores assigned to specific people), and Finn's
      # chore to-do list. Single view; reachable from the HA sidebar.
      finnView = {
        type = "sections";
        title = "Finn";
        icon = "mdi:account";
        path = "finn";
        max_columns = 2;
        badges = [
          {
            type = "entity";
            show_state = true;
            show_icon = true;
            entity = "sensor.nougat_battery_level";
            color = "state";
          }
        ];
        sections = [
          # ── CommuteCompass: active alarm controls + always-available nap ──
          {
            type = "grid";
            column_span = 2;
            cards = [
              {
                type = "heading";
                heading = "CommuteCompass";
                heading_style = "title";
                icon = "mdi:alarm";
              }
              commuteAlarmCard
              {
                type = "button";
                name = "Commute — nap 30 minutes";
                icon = "mdi:sleep";
                tap_action = {
                  action = "perform-action";
                  perform_action = "input_button.press";
                  target.entity_id = "input_button.commute_nap_30";
                };
                hold_action.action = "none";
                double_tap_action.action = "none";
              }
            ];
          }
          # ── Reminders: personal fridge nudges (hidden when empty) ─────────
          {
            type = "grid";
            column_span = 2;
            cards = [ nudgesCard ];
          }
          # ── Meds: alert (when pending) + mark-taken toggles ───────────────
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "Meds";
                heading_style = "title";
                icon = "mdi:pill";
              }
              medsCard
              {
                type = "grid";
                columns = 2;
                square = false;
                cards = [
                  (medToggle "input_boolean.morning_meds_taken" "Morning" "mdi:weather-sunny")
                  (medToggle "input_boolean.night_meds_taken" "Night" "mdi:weather-night")
                ];
              }
            ];
          }
          # ── To-do: Finn's chores + today's calendar ───────────────────────
          {
            type = "grid";
            cards = [
              {
                type = "heading";
                heading = "To-do";
                heading_style = "title";
                icon = "mdi:format-list-checks";
              }
              choresTodo
              (calendarToday "calendar.finn" "#f97316")
            ];
          }
          # ── Upkeep: vacuum / humidifier consumable warnings ───────────────
          {
            type = "grid";
            column_span = 2;
            cards = [
              {
                type = "heading";
                heading = "Upkeep";
                heading_style = "title";
                icon = "mdi:wrench";
              }
              consumableChips
              {
                type = "custom:mushroom-chips-card";
                alignment = "start";
                chips = [
                  {
                    type = "template";
                    icon = "mdi:robot-vacuum-variant";
                    icon_color = "blue";
                    content = "Cleaning";
                    tap_action = {
                      action = "navigate";
                      navigation_path = "/nixos-home/cleaning";
                    };
                  }
                ];
              }
            ];
          }
        ]
        # ── Reorder: Finn's personal one-tap buy buttons (owner-tagged) ───────
        # Folded into this existing dashboard rather than standing up a separate
        # one. Hidden entirely until a catalog item carries "owner": "Finn".
        ++ lib.optional (finnReorderGrid != null) {
          type = "grid";
          column_span = 2;
          cards = [
            {
              type = "heading";
              heading = "Reorder";
              heading_style = "title";
              icon = "mdi:cart";
            }
            finnReorderGrid
          ];
        };
      };

      homeDashboard = yamlFormat.generate "lovelace-home.yaml" {
        title = "Home";
        views = [
          homeView
          cleaningView
          lightsView
          weekView
        ];
      };

      finnDashboard = yamlFormat.generate "lovelace-finn.yaml" {
        title = "Finn";
        views = [ finnView ];
      };
    in
    {
      # Declaring these emits lovelace.resources (yaml resource_mode), so custom:
      # cards used by dashboards on iot must be listed here unless their custom
      # component manages resources itself. The UIX custom component supplies
      # existing card_mod: styling and manages its own resources.
      services.home-assistant.customLovelaceModules = with pkgs.home-assistant-custom-lovelace-modules; [
        mushroom
        auto-entities
        button-card
        mini-graph-card
        clock-weather-card
        atomic-calendar-revive
        kiosk-mode # powers the `?kiosk` query param (hides header/sidebar)
        # + today-card (custom derivation) if the kiosk's today-card is ever
        #   migrated verbatim; this dashboard swaps it for atomic-calendar-revive.
      ];

      services.home-assistant.config.lovelace.dashboards.nixos-home = {
        mode = "yaml";
        filename = "${homeDashboard}";
        title = "Home";
        icon = "mdi:home";
        show_in_sidebar = true;
      };

      # Finn's private dashboard — sidebar only (the shared iPad kiosk points at
      # /nixos-home/home and never shows the sidebar, so this stays off it).
      services.home-assistant.config.lovelace.dashboards.nixos-finn = {
        mode = "yaml";
        filename = "${finnDashboard}";
        title = "Finn";
        icon = "mdi:account";
        show_in_sidebar = true;
      };

      # Reload on rebuild when either generated dashboard changes (no manual push).
      systemd.services.home-assistant.reloadTriggers = [
        homeDashboard
        finnDashboard
      ];
    };
}
