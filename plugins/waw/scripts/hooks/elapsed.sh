#!/usr/bin/env bash
# elapsed.sh: PostToolUse hook for Claude workers. agent.sh passes it with --settings; it is not
# in any settings.json. Tells the worker how long its run has worked, about every 10 minutes.
#
# Env (set by agent.sh): AGENT_STARTED (epoch seconds), AGENT_TIMEOUT_MIN, AGENT_RUN_DIR,
#   AGENT_NAME; optional AGENT_ELAPSED_EVERY (seconds between lines, default 600).
#   Any of the first four empty, or not a number where a number is expected: no output.
# State: $AGENT_RUN_DIR/$AGENT_NAME.elapsed holds the epoch of the last line (none: AGENT_STARTED).
# Output: when AGENT_ELAPSED_EVERY seconds have passed since the last line, one JSON line
#   {"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"Elapsed: <m> of <N> min."}}
#   otherwise nothing. Always exits 0. No jq: nothing.
# Portable to macOS /bin/bash 3.2.
set -u

cat >/dev/null
command -v jq >/dev/null 2>&1 || exit 0
case ${AGENT_STARTED:-} in '' | *[!0-9]*) exit 0 ;; esac
case ${AGENT_TIMEOUT_MIN:-} in '' | *[!0-9]*) exit 0 ;; esac
[ -n "${AGENT_RUN_DIR:-}" ] && [ -n "${AGENT_NAME:-}" ] || exit 0
every=${AGENT_ELAPSED_EVERY:-600}
case $every in '' | *[!0-9]*) every=600 ;; esac

mark=$AGENT_RUN_DIR/$AGENT_NAME.elapsed
now=$(date +%s)
last=$AGENT_STARTED
if [ -f "$mark" ]; then
  m=$(cat "$mark" 2>/dev/null)
  case $m in '' | *[!0-9]*) ;; *) last=$m ;; esac
fi
[ $((now - last)) -ge "$every" ] || exit 0
printf '%s\n' "$now" >"$mark" 2>/dev/null || exit 0
jq -nc --arg t "Elapsed: $(((now - AGENT_STARTED) / 60)) of $AGENT_TIMEOUT_MIN min." \
  '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $t}}'
exit 0
