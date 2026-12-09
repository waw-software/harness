#!/usr/bin/env bash
# tests/elapsed-hook.test.sh — hooks/elapsed.sh, the PostToolUse hook that tells a Claude worker
# how long its run has worked. Sourced by tests/run.sh (TEST_ROOT, SETUP_UNDER_TEST, fail,
# assert_eq, assert_contains, assert_exit).
set -u

HOOK=$SETUP_UNDER_TEST/hooks/elapsed.sh
RUN=$TEST_ROOT/run
mkdir -p "$RUN"

hook() { # hook: one call of the hook with the env of the current case
  printf '{}\n' | bash "$HOOK"
}

case_emits_after_interval() {
  local out
  out=$(AGENT_STARTED=$(( $(date +%s) - 1300 )) AGENT_TIMEOUT_MIN=60 AGENT_RUN_DIR=$RUN \
    AGENT_NAME=w1 AGENT_ELAPSED_EVERY=600 hook) || fail "the hook exited nonzero"
  assert_eq "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.additionalContext')" "Elapsed: 21 of 60 min." "the line"
  assert_eq "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" PostToolUse "the event name"
  [ -f "$RUN/w1.elapsed" ] || fail "no mark file"
}

case_quiet_within_interval() {
  local out rc=0
  out=$(AGENT_STARTED=$(( $(date +%s) - 1300 )) AGENT_TIMEOUT_MIN=60 AGENT_RUN_DIR=$RUN \
    AGENT_NAME=w1 AGENT_ELAPSED_EVERY=600 hook) || rc=$?
  assert_eq "$rc" 0 "exit code"
  assert_eq "$out" "" "nothing within the interval"
}

case_quiet_without_env() {
  local out rc=0
  out=$(env -u AGENT_STARTED AGENT_TIMEOUT_MIN=60 AGENT_RUN_DIR=$RUN AGENT_NAME=w2 \
    AGENT_ELAPSED_EVERY=0 bash "$HOOK" </dev/null) || rc=$?
  assert_eq "$rc" 0 "exit code"
  assert_eq "$out" "" "nothing without AGENT_STARTED"
}

case_every_zero() {
  local a b
  a=$(AGENT_STARTED=$(( $(date +%s) - 100 )) AGENT_TIMEOUT_MIN=60 AGENT_RUN_DIR=$RUN \
    AGENT_NAME=w3 AGENT_ELAPSED_EVERY=0 hook)
  b=$(AGENT_STARTED=$(( $(date +%s) - 100 )) AGENT_TIMEOUT_MIN=60 AGENT_RUN_DIR=$RUN \
    AGENT_NAME=w3 AGENT_ELAPSED_EVERY=0 hook)
  assert_contains "$a" "Elapsed: 1 of 60 min." "first call"
  assert_contains "$b" "Elapsed: 1 of 60 min." "second call"
}

case_emits_after_interval
case_quiet_within_interval
case_quiet_without_env
case_every_zero
printf 'elapsed-hook.test.sh: all four cases passed\n'
