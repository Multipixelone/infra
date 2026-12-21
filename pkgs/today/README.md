# Today

`today` shows the schedule cached by the refresh worker. The display commands read that same local snapshot; none schedules or changes an alarm.

## Sleep planning

- `today --sleep` shows the time remaining until the first planned wake. A later final deadline, when available, is separate. Neither is confirmation that a device will ring.
- `today --sleep --goal-minutes 480` also shows when to get into bed for an eight-hour window. This is an example, not a default. Choose a whole number from 1 to 1440. The calculation uses elapsed time, including on nights when the clocks change.

Time in bed is not a prediction of sleep duration or sleep stages. If alarms are off, a fresh future wake target can still inform your bedtime. Today labels it **alarm disabled**: it won't ring. If skip status is unverified, the target is shown with a warning only in the explicit sleep view. Today never substitutes a nap, a calendar event, or a phone acknowledgment for a wake target.

## Terminal views

`today --prompt` shows the next prep, departure, or start countdown. Between 22:00 and 04:00 in the schedule's time zone, it can instead show time until a planned wake within 12 hours. This fallback needs a fresh available or partial timeline with no known active activity or upcoming prep. It counts down to a target, not a verified gap in your calendar. A disabled target says `alarm off`.

`today --progress` shows the active event, preparation, or commute in Zellij. During the same overnight window, once the last known commitment has ended, it can show `Wake 05:30 · 7h30 left · 7h00 in 30m`. The last number is how much time would remain if you stayed up another half hour. It disappears when fewer than 31 whole minutes remain. No sleep goal is needed.

A verified planning target with alarms disabled reads `Target 05:30 (alarm off) · 7h30 left` instead. A future commitment blocks the overnight view even if its preparation time is unknown. Otherwise the widget stays blank while idle. `today --compact` remains the countdown for a verified usable interval only.
