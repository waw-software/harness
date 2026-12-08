#!/usr/bin/env bash
# tests/agent-events.test.sh — agent.sh events stays armed between workers and ends only when no
# worker of its directory has run for AGENT_EVENTS_IDLE seconds. The workers are sleeps this test
# starts, entered in the registry by hand. Sourced by tests/run.sh (TEST_ROOT, SETUP_UNDER_TEST,
# fail, assert_*).
set -u

AGENT=$SETUP_UNDER_TEST/agent.sh
REG=$AGENT_STATE_DIR/workers
mkdir -p "$REG"

reset() { # reset <case>: a new run dir and an empty registry
  rm -f "$REG"/*.tsv
  mkdir -p "$TEST_ROOT/$1"
  RD=$(cd "$TEST_ROOT/$1" && pwd -P)
  OUT=$TEST_ROOT/$1.out
}

start_worker() { # start_worker <name>: a registry entry for a new sleep; sets WPID
  sleep 60 &
  WPID=$!
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$WPID" "$(date +%s)" "$1" developer m "$RD" "$RD/$1.jsonl" "$RD" \
    >"$REG/$1.tsv"
}

start_watch() { # start_watch <idle>: sets EPID; returns once the watch follows events.log
  AGENT_EVENTS_IDLE=$1 bash "$AGENT" events "$RD" >"$OUT" 2>&1 &
  EPID=$!
  sleep 3
}

stop_worker() { # stop_worker <pid>
  kill "$1"
  wait "$1" 2>/dev/null
}

wait_end() { # wait_end <seconds>: the watch exits 0 within them
  local n=0
  while kill -0 "$EPID" 2>/dev/null; do
    [ "$n" -lt "$1" ] || { kill "$EPID"; fail "watch still running after $1 s: $(cat "$OUT")"; }
    sleep 1
    n=$((n + 1))
  done
  wait "$EPID" || fail "watch exit $?: $(cat "$OUT")"
}

case_events_idle_ends_after_setting() {
  local killed
  reset idle
  start_worker dev-a
  start_watch 4
  stop_worker "$WPID"
  killed=$(date +%s)
  wait_end 15
  [ $(($(date +%s) - killed)) -ge 3 ] || fail "watch ended $(($(date +%s) - killed)) s after the worker, before the idle time"
  assert_contains "$(cat "$OUT")" "NO WORKERS RUNNING in $RD: events watch ended" "end line"
  assert_contains "$(cat "$OUT")" "(no worker for 4s)" "idle time in the end line"
}

case_events_survive_gap() {
  reset gap
  start_worker dev-a
  start_watch 6
  stop_worker "$WPID"
  sleep 2
  start_worker dev-b
  printf '12:00:00 QUESTION dev-b: q1: x\n' >>"$RD/events.log"
  sleep 3
  kill -0 "$EPID" 2>/dev/null || fail "watch ended in the gap between workers: $(cat "$OUT")"
  assert_contains "$(cat "$OUT")" "12:00:00 QUESTION dev-b: q1: x" "event of the second worker"
  # longer than the idle time since the first worker ended: only a running worker keeps it
  sleep 5
  kill -0 "$EPID" 2>/dev/null || fail "watch ended while the second worker ran: $(cat "$OUT")"
  stop_worker "$WPID"
  wait_end 18
  assert_contains "$(cat "$OUT")" "(no worker for 6s)" "idle time in the end line"
}

case_events_none_ran() {
  reset none
  start_watch 3
  wait_end 5
  assert_contains "$(cat "$OUT")" "NO WORKERS RUNNING in $RD: events watch ended (no worker for 3s)" "end line"
}

case_events_bad_idle() {
  local bad rc err
  reset bad
  for bad in abc 0 1.5; do
    # a worker is registered so that an accepted value shows as a running watch, not a pass
    start_worker dev-a
    AGENT_EVENTS_IDLE=$bad bash "$AGENT" events "$RD" >"$OUT" 2>&1 &
    EPID=$!
    sleep 2
    if kill -0 "$EPID" 2>/dev/null; then kill "$EPID"; fail "AGENT_EVENTS_IDLE=$bad was accepted"; fi
    rc=0
    wait "$EPID" || rc=$?
    err=$(cat "$OUT")
    assert_eq "$rc" 2 "exit for AGENT_EVENTS_IDLE=$bad"
    assert_contains "$err" "AGENT_EVENTS_IDLE must be whole seconds" "message for $bad"
    stop_worker "$WPID"
  done
}

case_events_idle_ends_after_setting
case_events_survive_gap
case_events_none_ran
case_events_bad_idle
printf 'agent-events.test.sh: all four cases passed\n'
