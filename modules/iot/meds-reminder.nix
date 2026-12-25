{
  configurations.nixos.iot.module =
    _:
    let
      morningBool = "input_boolean.morning_meds_taken";
      nightBool = "input_boolean.night_meds_taken";
      notifyFinn = "notify.mobile_app_nougat";
    in
    {
      # ── Helpers ──────────────────────────────────────────────────────
      services.home-assistant.config = {
        input_boolean = {
          morning_meds_taken = {
            name = "Morning meds taken";
            icon = "mdi:pill";
          };
          night_meds_taken = {
            name = "Night meds taken";
            icon = "mdi:pill";
          };
        };

        # ── Dashboard visibility sensor ────────────────────────────────────
        # binary_sensor.meds_needed is "on" while a med is unchecked inside its
        # window: morning 04:00-22:00, night 22:00-03:00.  Night ends at 03:00
        # on purpose, so the daily reset can't redisplay a night already checked
        # off.  The windows never overlap, so at most one med is pending.  The
        # Finn dashboard's conditional card reads this sensor for visibility and
        # its attributes for which med to show.
        template = [
          {
            binary_sensor = [
              {
                name = "Meds Needed";
                unique_id = "meds_needed";
                icon = "mdi:pill";
                state = ''
                  {% set morning = is_state('input_boolean.morning_meds_taken', 'off') and 4 <= now().hour < 22 %}
                  {% set night = is_state('input_boolean.night_meds_taken', 'off') and (now().hour >= 22 or now().hour < 3) %}
                  {{ 'on' if (morning or night) else 'off' }}
                '';
                attributes = {
                  morning_pending = ''
                    {{ is_state('input_boolean.morning_meds_taken', 'off') and 4 <= now().hour < 22 }}
                  '';
                  night_pending = ''
                    {{ is_state('input_boolean.night_meds_taken', 'off') and (now().hour >= 22 or now().hour < 3) }}
                  '';
                };
              }
            ];
          }
        ];
      };

      # ── Automations ──────────────────────────────────────────────────
      iotHass.nixAutomations = [
        # 1. Morning Meds — 7:30 AM wake cue
        #    The only meds notification. Fires only if morning meds are unchecked.
        {
          alias = "Meds: Morning — 7:30 AM wake cue";
          id = "meds_morning_wake";
          mode = "single";
          triggers = [
            {
              trigger = "time";
              at = "07:30:00";
            }
          ];
          conditions = [
            {
              condition = "state";
              entity_id = morningBool;
              state = "off";
            }
          ];
          actions = [
            {
              action = notifyFinn;
              data = {
                title = "Morning meds";
                message = "Start with a glass of water.";
                data.tag = "meds-morning";
              };
            }
          ];
        }

        # 2. Daily Reset — 3 AM
        #    Reset both booleans so they're fresh for the new day.
        {
          alias = "Meds: Daily reset";
          id = "meds_daily_reset";
          mode = "single";
          triggers = [
            {
              trigger = "time";
              at = "03:00:00";
            }
          ];
          actions = [
            {
              action = "input_boolean.turn_off";
              target.entity_id = morningBool;
            }
            {
              action = "input_boolean.turn_off";
              target.entity_id = nightBool;
            }
          ];
        }
      ];
    };
}
