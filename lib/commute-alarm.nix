# Shared by link's alarm publisher and iot's wake-window consumers.
# L is the buffered leave_at, not the route's departure time.
let
  windowSnoozeMinutes = 10;
in
{
  firstAlarmLeadMinutes = 40;
  inherit windowSnoozeMinutes;
  manualSnoozeCycleSeconds = windowSnoozeMinutes * 60;
  manualSnoozesMax = 12;
  lightFadeMinutes = 10;
  statusMaxAgeSeconds = 90;
}
