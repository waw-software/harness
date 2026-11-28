#!/usr/bin/env bash
# tests/ledger-lib.test.sh — scripts/lib/ledger.sh: record check, locked append, the stale
# and the held lock, the home chain and price_any. Sourced by tests/run.sh (TEST_ROOT,
# SETUP_UNDER_TEST, AGENT_STATE_DIR, fail, assert_eq, assert_contains).
set -u

LIB=$SETUP_UNDER_TEST/lib/ledger.sh
[ -r "$LIB" ] || fail "no $LIB"
. "$LIB"
export LEDGER_OWNERLESS_WAIT=0.2 # ownerless locks are reaped after this wait

LEDGER=$AGENT_STATE_DIR/ledger.jsonl
LOCK=$AGENT_STATE_DIR/ledger.lock.d
NOW=2026-01-02T03:04:05+0000

reset_state() { rm -rf "$AGENT_STATE_DIR"; mkdir -p "$AGENT_STATE_DIR"; }
lines_of() { if [ -f "$1" ]; then wc -l <"$1" | tr -d ' '; else echo 0; fi; }

case_append_shape() {
  reset_state
  ledger_append "{\"v\": 1,
    \"kind\": \"test\", \"t\": \"$NOW\"}" || fail "append of a valid record returned $?"
  assert_eq "$(lines_of "$LEDGER")" 1 "one line"
  assert_eq "$(jq -r .kind "$LEDGER")" test "the line is the record"
  local bad rc
  for bad in "{\"kind\":\"test\",\"t\":\"$NOW\"}" 'not json' '[1]' ''; do
    rc=0
    ledger_append "$bad" 2>"$TEST_ROOT/bad.err" || rc=$?
    assert_eq "$rc" 0 "return of an invalid record [$bad]"
    assert_contains "$(cat "$TEST_ROOT/bad.err")" "ledger" "warning for [$bad]"
  done
  assert_eq "$(lines_of "$LEDGER")" 1 "invalid records write nothing"
}

case_concurrent_writers() {
  reset_state
  local i pad
  pad=$(printf '%020000d' 0)
  for i in $(seq 1 30); do
    ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":$i,\"pad\":\"$pad\"}" &
  done
  wait
  assert_eq "$(jq -c . "$LEDGER" | wc -l | tr -d ' ')" 30 "parsed records"
  assert_eq "$(lines_of "$LEDGER")" 30 "lines"
  while IFS= read -r i; do
    printf '%s\n' "$i" | jq -e '.pad | length == 20000' >/dev/null || fail "a torn line"
  done <"$LEDGER"
  assert_eq "$(jq -s -c 'map(.id) | sort' "$LEDGER")" "$(jq -nc '[range(1; 31)]')" "ids"
  assert_eq "$(ls -A "$AGENT_STATE_DIR/ledger.d" 2>/dev/null)" "" "no spill files"
}

case_stale_lock() {
  reset_state
  mkdir "$LOCK"
  local old
  old=$(date -v-60S +%Y%m%d%H%M.%S 2>/dev/null) || old=$(date -d '60 seconds ago' +%Y%m%d%H%M.%S)
  touch -t "$old" "$LOCK"
  ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\"}"
  assert_eq "$(lines_of "$LEDGER")" 1 "appended past a stale lock"
  [ ! -e "$LOCK" ] || fail "the lock dir is still there"
}

case_stale_lock_two_writers() {
  reset_state
  mkdir "$LOCK"
  local old w i
  old=$(date -v-20S +%Y%m%d%H%M.%S 2>/dev/null) || old=$(date -d '20 seconds ago' +%Y%m%d%H%M.%S)
  touch -t "$old" "$LOCK"
  for w in 1 2; do
    for i in $(seq 1 50); do
      ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":\"$w-$i\"}"
    done &
  done
  wait
  set -- "$LEDGER"
  for i in "$AGENT_STATE_DIR"/ledger.d/*; do [ ! -f "$i" ] || set -- "$@" "$i"; done
  assert_eq "$(cat "$@" | wc -l | tr -d ' ')" 100 "lines in the ledger and the spill files"
  assert_eq "$(cat "$@" | jq -s 'map(.id) | unique | length')" 100 "distinct valid records"
  assert_eq "$(ls -d "$AGENT_STATE_DIR"/ledger.lock* 2>/dev/null)" "" "no lock dir left"
}

# The race, forced: this writer sees the stale lock, and before it acts another writer
# removes that lock and takes a fresh one.
case_stale_seen_then_retaken() {
  reset_state
  mkdir "$LOCK"
  (
    eval "real_$(declare -f _ledger_stale)"
    _ledger_stale() {
      if [ ! -e "$TEST_ROOT/retaken" ]; then
        : >"$TEST_ROOT/retaken" # the other writer's lock is there now, with a new mtime
        rmdir "$LOCK" && mkdir "$LOCK" && printf '%s\n' "$$" >"$LOCK/owner"
        return 0
      fi
      real__ledger_stale "$@"
    }
    LEDGER_LOCK_TRIES=3 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\"}" 2>/dev/null
  )
  [ -e "$TEST_ROOT/retaken" ] || fail "the staleness check was never reached"
  [ -d "$LOCK" ] || fail "the other writer's fresh lock was removed"
  assert_eq "$(lines_of "$LEDGER")" 0 "wrote while another writer held the lock"
  assert_eq "$(cat "$AGENT_STATE_DIR"/ledger.d/* | jq -r .kind)" test "the record was spilled"
}

# Forced too: right after its pid is read, the owner releases and exits, and a live writer
# takes the lock. "That pid is dead" says nothing about this lock.
case_owner_released_and_exited() {
  reset_state
  local d rc=0
  sh -c 'exit 0' &
  d=$!
  wait "$d"
  mkdir "$LOCK"
  printf '%s\n' "$d" >"$LOCK/owner"
  (
    eval "real_$(declare -f _ledger_owner)"
    _ledger_owner() {
      real__ledger_owner "$@" || return 1
      if [ ! -e "$TEST_ROOT/exited" ]; then
        : >"$TEST_ROOT/exited"
        rm -rf "$LOCK" && mkdir "$LOCK" && printf '%s\n' "$$" >"$LOCK/owner"
      fi
    }
    _ledger_reap "$LOCK"
  ) || rc=$?
  [ -e "$TEST_ROOT/exited" ] || fail "the owner was never read"
  assert_eq "$rc" 1 "reaped a live writer's lock"
  assert_eq "$(cat "$LOCK/owner" 2>/dev/null)" "$$" "the live writer's lock"
}

case_held_lock_spills() {
  reset_state
  mkdir "$LOCK"
  printf '%s\n' "$$" >"$LOCK/owner" # another live writer's
  local rc=0 spill
  LEDGER_LOCK_TRIES=3 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":7}" \
    2>"$TEST_ROOT/spill.err" || rc=$?
  assert_eq "$rc" 0 "return with a held lock"
  assert_eq "$(lines_of "$LEDGER")" 0 "nothing in the ledger"
  set -- "$AGENT_STATE_DIR"/ledger.d/*
  [ $# -eq 1 ] && [ -f "$1" ] || fail "expected one spill file, got: $*"
  spill=$1
  assert_eq "$(jq -r .id "$spill")" 7 "the spilled record"
  assert_contains "$(cat "$TEST_ROOT/spill.err")" "ledger" "warning on stderr"
  [ -d "$LOCK" ] || fail "another writer's fresh lock was removed"
}

case_live_owner_old_lock_kept() {
  reset_state
  local p old owner stale=no
  sleep 30 >/dev/null 2>&1 &
  p=$!
  mkdir "$LOCK"
  printf '%s\n' "$p" >"$LOCK/owner"
  old=$(date -v-60S +%Y%m%d%H%M.%S 2>/dev/null) || old=$(date -d '60 seconds ago' +%Y%m%d%H%M.%S)
  touch -t "$old" "$LOCK"
  # asked directly too: a reap that only fails to rmdir a non-empty lock would look the same
  ! _ledger_stale "$LOCK" || stale=yes
  LEDGER_LOCK_TRIES=3 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":8}" \
    2>"$TEST_ROOT/live.err"
  owner=$(cat "$LOCK/owner" 2>/dev/null)
  kill "$p"
  wait "$p" 2>/dev/null || true
  assert_eq "$stale" no "a live owner's old lock is stale"
  assert_eq "$(lines_of "$LEDGER")" 0 "wrote while a live writer held the lock"
  assert_eq "$owner" "$p" "the live writer's lock"
  set -- "$AGENT_STATE_DIR"/ledger.d/*
  [ $# -eq 1 ] && [ -f "$1" ] || fail "expected one spill file, got: $*"
  assert_eq "$(jq -r .id "$1")" 8 "the spilled record"
}

case_dead_owner_reaped() {
  reset_state
  local d
  sh -c 'exit 0' &
  d=$!
  wait "$d"
  mkdir "$LOCK"
  printf '%s\n' "$d" >"$LOCK/owner"
  LEDGER_LOCK_TRIES=3 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\"}" \
    2>"$TEST_ROOT/dead.err"
  assert_eq "$(lines_of "$LEDGER")" 1 "appended past a dead writer's lock"
  assert_eq "$(ls -A "$AGENT_STATE_DIR/ledger.d" 2>/dev/null)" "" "no spill files"
  assert_eq "$(ls -d "$AGENT_STATE_DIR"/ledger.lock* 2>/dev/null)" "" "no lock dir left"
}

case_ownerless_fresh_lock_reaped() {
  reset_state
  mkdir "$LOCK"
  ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\"}" 2>"$TEST_ROOT/ownerless.err"
  assert_eq "$(lines_of "$LEDGER")" 1 "appended past an ownerless lock"
  assert_eq "$(ls -d "$AGENT_STATE_DIR"/ledger.lock* 2>/dev/null)" "" "no lock dir left"
}

case_owner_appears_during_wait() {
  reset_state
  mkdir "$LOCK"
  (
    sleep 0.05
    printf '%s\n' "$$" >"$LOCK/owner.tmp"
    mv "$LOCK/owner.tmp" "$LOCK/owner"
  ) &
  local w=$!
  LEDGER_OWNERLESS_WAIT=0.5 LEDGER_LOCK_TRIES=2 \
    ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":9}" 2>"$TEST_ROOT/appears.err"
  wait "$w"
  assert_eq "$(lines_of "$LEDGER")" 0 "wrote while a new writer held the lock"
  assert_eq "$(cat "$LOCK/owner" 2>/dev/null)" "$$" "the new writer's lock"
  set -- "$AGENT_STATE_DIR"/ledger.d/*
  [ $# -eq 1 ] && [ -f "$1" ] || fail "expected one spill file, got: $*"
  assert_eq "$(jq -r .id "$1")" 9 "the spilled record"
}

# No clock and no mtime, however wrong, makes a live or a freshly owned lock stale.
case_clock_step_ignored() {
  reset_state
  local p verdicts
  sleep 30 >/dev/null 2>&1 &
  p=$!
  mkdir "$LOCK"
  printf '%s\n' "$p" >"$LOCK/owner"
  verdicts=$(
    date() { echo 9999999999; }
    stat() { echo 0; }
    ! _ledger_stale "$LOCK" || echo "live owner: stale"
    rm "$LOCK/owner"
    (
      sleep 0.05
      printf '%s\n' "$p" >"$LOCK/owner"
    ) >/dev/null &
    w=$!
    ! LEDGER_OWNERLESS_WAIT=0.2 _ledger_stale "$LOCK" || echo "owner appeared: stale"
    # its own child by pid: a bare wait in this subshell spins forever on bash 5.3, which
    # also tries the inherited sleep job of the parent shell
    wait "$w"
  )
  kill "$p"
  wait "$p" 2>/dev/null || true
  assert_eq "$verdicts" "" "verdicts under a stepped clock"
}

# Forced: this writer stalls right after its mkdir; its lock is reaped and a successor (this
# test shell, live) takes it.
case_stalled_acquirer_loses_lock() {
  reset_state
  (
    mkdir() {
      if [ "$1" = "$LOCK" ] && [ ! -e "$TEST_ROOT/stalled" ]; then
        : >"$TEST_ROOT/stalled"
        command mkdir "$LOCK" && rmdir "$LOCK" && command mkdir "$LOCK" &&
          printf '%s\n' "$$" >"$LOCK/owner"
        return 0
      fi
      command mkdir "$@"
    }
    LEDGER_LOCK_TRIES=2 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":10}" \
      2>"$TEST_ROOT/stalled.err"
  )
  [ -e "$TEST_ROOT/stalled" ] || fail "the lock was never taken"
  assert_eq "$(lines_of "$LEDGER")" 0 "wrote after losing the lock"
  assert_eq "$(cat "$LOCK/owner" 2>/dev/null)" "$$" "the successor's lock"
  [ -d "$LOCK" ] || fail "the successor's lock was removed"
  assert_eq "$(ls "$LOCK"/owner.* 2>/dev/null)" "" "no owner.* left in the lock"
  set -- "$AGENT_STATE_DIR"/ledger.d/*
  [ $# -eq 1 ] && [ -f "$1" ] || fail "expected one spill file, got: $*"
  assert_eq "$(jq -r .id "$1")" 10 "the spilled record"
}

# The publish step alone: mkdir "succeeds" although the lock already has a successor's owner.
case_successor_owner_not_overwritten() {
  reset_state
  command mkdir "$LOCK"
  printf '%s\n' "$$" >"$LOCK/owner"
  (
    mkdir() {
      [ "$1" != "$LOCK" ] || return 0
      command mkdir "$@"
    }
    LEDGER_LOCK_TRIES=1 ledger_append "{\"v\":1,\"kind\":\"test\",\"t\":\"$NOW\",\"id\":11}" \
      2>"$TEST_ROOT/successor.err"
  )
  assert_eq "$(cat "$LOCK/owner" 2>/dev/null)" "$$" "the successor's owner"
  assert_eq "$(lines_of "$LEDGER")" 0 "wrote under a successor's lock"
  assert_eq "$(ls "$LOCK"/owner.* 2>/dev/null)" "" "no owner.* left in the lock"
  set -- "$AGENT_STATE_DIR"/ledger.d/*
  [ $# -eq 1 ] && [ -f "$1" ] || fail "expected one spill file, got: $*"
  assert_eq "$(jq -r .id "$1")" 11 "the spilled record"
}

# Forced: the reaper finds an ownerless lock stale, and before it removes anything the
# stalled writer publishes its owner.
case_owner_published_after_verdict() {
  reset_state
  mkdir "$LOCK"
  local rc=0
  (
    _ledger_stale() { printf '%s\n' "$$" >"$LOCK/owner"; }
    _ledger_reap "$LOCK"
  ) || rc=$?
  assert_eq "$rc" 1 "reaped a lock whose owner was just published"
  assert_eq "$(cat "$LOCK/owner" 2>/dev/null)" "$$" "the published owner"
}

case_home_chain() {
  assert_eq "$(unset AGENT_STATE_DIR WAW_HOME; CLAUDE_CONFIG_DIR=$TEST_ROOT/cc ledger_file)" \
    "$TEST_ROOT/cc/waw/state/ledger.jsonl" "from CLAUDE_CONFIG_DIR"
  assert_eq "$(unset AGENT_STATE_DIR WAW_HOME CLAUDE_CONFIG_DIR CLAUDE_HOME; ledger_file)" \
    "$HOME/.claude/waw/state/ledger.jsonl" "from HOME"
  assert_eq "$(unset AGENT_STATE_DIR; WAW_HOME=$TEST_ROOT//wh ledger_file)" \
    "$TEST_ROOT/wh/state/ledger.jsonl" "from WAW_HOME, // collapsed"
  assert_eq "$(CLAUDE_CONFIG_DIR=$TEST_ROOT/cc; AGENT_STATE_DIR=$TEST_ROOT/sd ledger_file)" \
    "$TEST_ROOT/sd/ledger.jsonl" "AGENT_STATE_DIR wins"
}

case_price_any() {
  : >"$TEST_ROOT/empty-prices.tsv"
  local AGENT_PRICES=$TEST_ROOT/empty-prices.tsv
  assert_eq "$(price_any claude-opus-5-5)" "4 20 0.2 5 8" "opus from the defaults"
  assert_eq "$(price_any claude-sonnet-5-5)" "2 10 0.1 2.5 4" "sonnet"
  assert_eq "$(price_any claude-haiku-5-5)" "0.1 0.5 0.01 0.125 0.2" "haiku"
  assert_eq "$(price_any claude-fable-5-2)" "8 40 0.2 10 16" "fable"
  assert_eq "$(price_any no-such-model)" "" "unknown model"
  printf '# p\nclaude-opus-5-5\t1\t2\t0.1\t\nMy Model (x)\t3\t4\t0.5\t6\t7\n' >"$AGENT_PRICES"
  assert_eq "$(price_any claude-opus-5-5)" "1 2 0.1 1 2" "own file first; empty cw and cw1h"
  assert_eq "$(price_any 'My Model (x)')" "3 4 0.5 6 7" "six columns, spaces in the name"
}

case_project() {
  local repo=$TEST_ROOT/proj-x
  git init -q "$repo"
  git -C "$repo" commit -q --allow-empty -m init
  git -C "$repo" worktree add -q "$TEST_ROOT/wt-y" -b wt-y
  assert_eq "$(ledger_project "$repo")" proj-x "main checkout"
  assert_eq "$(ledger_project "$TEST_ROOT/wt-y")" proj-x "a worktree"
  mkdir -p "$TEST_ROOT/plain-z"
  assert_eq "$(GIT_CEILING_DIRECTORIES=$TEST_ROOT ledger_project "$TEST_ROOT/plain-z")" plain-z \
    "not a repository"
}

case_append_shape
case_concurrent_writers
case_stale_lock
case_stale_lock_two_writers
case_stale_seen_then_retaken
case_owner_released_and_exited
case_held_lock_spills
case_live_owner_old_lock_kept
case_dead_owner_reaped
case_ownerless_fresh_lock_reaped
case_owner_appears_during_wait
case_clock_step_ignored
case_stalled_acquirer_loses_lock
case_successor_owner_not_overwritten
case_owner_published_after_verdict
case_home_chain
case_price_any
case_project
printf 'ledger-lib.test.sh: all eighteen cases passed\n'
