#!/bin/sh
# Claude Code status line command (opt-in bridge for UsageWidget).
# Claude Code passes session JSON on stdin. Only its `rate_limits` object is forwarded, and only
# to the UsageWidget menu bar app on this Mac (127.0.0.1). Nothing else leaves this script.
# stdout becomes the status line text.
input=$(cat)
payload=$(printf '%s' "$input" | /usr/bin/jq -c '{rate_limits: (.rate_limits // null)}' 2>/dev/null) || exit 0

# Fire and forget: the status line must not wait on the app, which may not be running.
(printf '%s' "$payload" | /usr/bin/curl -s -m 1 -o /dev/null -X POST -H 'Content-Type: application/json' \
    --data-binary @- http://127.0.0.1:47613/claude-statusline >/dev/null 2>&1 &)

# Status line text: model name and limits. The model name is only printed here, never forwarded.
printf '%s' "$input" | /usr/bin/jq -r '
  [ (.model.display_name // empty),
    (.rate_limits.five_hour.used_percentage // empty | "5h \(. | round)%"),
    (.rate_limits.seven_day.used_percentage // empty | "7d \(. | round)%") ] | join(" · ")' 2>/dev/null
exit 0
