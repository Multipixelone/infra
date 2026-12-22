# Today

`today` shows the schedule cached by the refresh worker. The display commands read that same local snapshot; none schedules or changes an alarm.

## Briefing and Firefox

`today --briefing` prints title-free timing and supplied NYC commute advice, including explicitly planned returns. A fresh cache with no relevant facts produces no output; an unusable cache returns an error. `today --briefing --speak` uses local eSpeak NG and PipeWire on Linux instead of printing. Home Manager's `programs.today.speech.enable` adds those tools. Neither command refreshes the cache.

Link's `services.todayBriefing.wake.enable` is separately off by default. It requires a CommuteCompass revision with the wake dismissal hook. Only a new desktop dismissal of the commute wake window requests the user speech service, not a snooze, nap or delivery retry. If playback cleanup or volume and mute restoration fail, or the daemon restarted during the wake, it skips speech without blocking dismissal.

`programs.today.firefoxNativeMessaging.enable` registers `is.finnrut.commonplace_today` on Link and Hylia for `commonplace-today@finnrut.is` only. It serves the configured local cache through `json_snapshot`, without a network request or vault access. Registration doesn't install the extension. Persistent Firefox installation requires a separately signed XPI.

### Firefox bookmarks

For extension 0.3.0 and later, edit the ordered JSON array in `commonplace/firefox-bookmarks.json` in private `nix-secrets` to change **Elsewhere** on Link and Hylia. After publishing the private revision, run `just update-pins secrets` in infra, review the pin change, apply the updated Home Manager configuration on each device and open a new tab. No extension rebuild or signing is required. For one host, set `programs.today.firefox.bookmarks` in its Home Manager configuration instead:

```nix
programs.today.firefox.bookmarks = [
  { name = "Example"; icon = "globe"; url = "https://example.org/"; }
];
```

The list replaces the shared defaults in display order. Use `[]` to hide the section, or `null` to use the extension's bundled links on page load. Each entry has a name, a credential-free HTTPS URL, a bundled icon and an optional `handle`. The private list is unencrypted and the generated JSON goes into the Nix store. Never include credentials or access tokens. It is limited to 64 entries and 64 KiB. The native host reads it separately from the schedule cache, so links work offline.

## Sleep planning

- `today --sleep` shows the time remaining until the first planned wake. A later final deadline, when available, is separate. Neither is confirmation that a device will ring.
- `today --sleep --goal-minutes 480` also shows when to get into bed for an eight-hour window. This is an example, not a default. Choose a whole number from 1 to 1440. The calculation uses elapsed time, including on nights when the clocks change.

Time in bed is not a prediction of sleep duration or sleep stages. If alarms are off, a fresh future wake target can still inform your bedtime. Today labels it **alarm disabled**: it won't ring. If skip status is unverified, the target is shown with a warning only in the explicit sleep view. Today never substitutes a nap, a calendar event, or a phone acknowledgment for a wake target.

## Terminal views

`today --prompt` shows the next prep, departure, or start countdown. Between 22:00 and 04:00 in the schedule's time zone, it can instead show time until a planned wake within 12 hours. This fallback needs a fresh available or partial timeline with no known active activity or upcoming prep. It counts down to a target, not a verified gap in your calendar. A disabled target says `alarm off`.

`today --progress` shows the active event, preparation, or commute in Zellij. During the same overnight window, once the last known commitment has ended, it can show `Wake 05:30 · 7h30 left · 7h00 in 30m`. The last number is how much time would remain if you stayed up another half hour. It disappears when fewer than 31 whole minutes remain. No sleep goal is needed.

A verified planning target with alarms disabled reads `Target 05:30 (alarm off) · 7h30 left` instead. A future commitment blocks the overnight view even if its preparation time is unknown. Otherwise the widget stays blank while idle. `today --compact` remains the countdown for a verified usable interval only.
