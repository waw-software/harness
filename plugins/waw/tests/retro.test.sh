#!/usr/bin/env bash
# tests/retro.test.sh — retro.sh over a hand-written ledger: runs per role and model, fix runs
# per slice, events, the commander's stages, the period rule. Sourced by tests/run.sh
# (TEST_ROOT, SETUP_UNDER_TEST, fail, assert_eq, assert_contains, assert_exit).
set -u

RETRO=$SETUP_UNDER_TEST/retro.sh
FX=$TEST_ROOT/retro-fx
LEDGER=$FX/ledger.jsonl
mkdir -p "$FX/ledger.d"

run_rec() { # run_rec <kind> <t> <id> <name> <role> <model> <task> [<further fields>]
  local more=${8:-}
  [ -n "$more" ] || more='{}'
  jq -nc --arg kind "$1" --arg t "$2" --arg id "$3" --arg name "$4" --arg role "$5" \
    --arg model "$6" --arg task "$7" --argjson more "$more" \
    '{v: 1, kind: $kind, t: $t, project: "proj", task: $task, run_id: $id, name: $name,
      role: $role, model: $model} + $more'
}
done_rec() { # done_rec <status> <seconds> <turns> <steers> <usd> <cost incomplete>
  printf '{"status":"%s","seconds":%s,"turns":%s,"steers":%s,"cost_usd":%s,"cost_basis":"tokens","cost_incomplete":%s,"cost_cc":99}' "$@"
}
event_rec() { # event_rec <t> <type> <task> <text>
  jq -nc --arg t "$1" --arg type "$2" --arg task "$3" --arg text "$4" \
    '{v: 1, kind: "event", t: $t, project: "proj", task: $task, run_id: "r1", name: "dev-a",
      type: $type, text: $text}'
}
mark_rec() { # mark_rec <kind> <t> <session> <task> <stage> <cost>
  jq -nc --arg kind "$1" --arg t "$2" --arg s "$3" --arg task "$4" --arg stage "$5" --argjson cost "$6" \
    '{v: 1, kind: $kind, t: $t, session: $s, project: "proj", task: $task, stage: $stage,
      reason: null, cost_usd_cum: $cost, cost_basis: "transcript"}'
}

BLOCKED_TEXT='blocked by worker-guard: git commit is not allowed for a worker, report it instead'
{
  run_rec run-start 2026-03-01T09:00:00+0000 r1 dev-a developer m1 a
  run_rec run 2026-03-01T09:10:00+0000 r1 dev-a developer m1 a "$(done_rec ok 600 10 1 1.00 false)"
  run_rec run 2026-03-10T09:05:00+0000 r2 dev-a-fix1 developer m1 a "$(done_rec ok 300 5 0 0.50 true)"
  run_rec run 2026-03-10T09:20:00+0000 r3 dev-b developer m1 b "$(done_rec failed 300 10 0 2.00 false)"
  run_rec run 2026-03-01T09:30:00+0000 r4 inv-1 investigator m2 a "$(done_rec ok 120 3 0 0.25 false)"
  run_rec run-start 2026-03-10T09:40:00+0000 r5 tst-1 tester m3 b
  event_rec 2026-03-01T09:01:00+0000 BLOCKED a "$BLOCKED_TEXT"
  event_rec 2026-03-10T09:01:00+0000 BLOCKED a "$BLOCKED_TEXT"
  event_rec 2026-03-10T09:02:00+0000 QUESTION b 'which one?'
  # session S: two tasks
  mark_rec stage 2026-03-05T10:00:00+0000 S a plan 1.00
  mark_rec wait 2026-03-05T10:10:00+0000 S a plan 1.50
  mark_rec resume 2026-03-05T10:15:00+0000 S a plan 1.50
  mark_rec stage 2026-03-05T10:20:00+0000 S a build 2.00
  mark_rec stage 2026-03-05T10:50:00+0000 S b review 5.00
  mark_rec stage 2026-03-05T11:00:00+0000 S b 'done' 5.75
  # sessions T and U: a stage across each end of March
  mark_rec stage 2026-02-28T23:00:00+0000 T c early 0
  mark_rec stage 2026-03-01T01:00:00+0000 T c 'done' 7.00
  mark_rec stage 2026-03-31T23:00:00+0000 U c late 0
  mark_rec stage 2026-04-01T01:30:00+0000 U c 'done' 0.40
} >"$LEDGER"
event_rec 2026-03-10T09:03:00+0000 STALLED b 'no step for 10 minutes' >"$FX/ledger.d/a1B2c3"

# retro <args>: the report of March, with runs of spaces squeezed
retro() { bash "$RETRO" --ledger "$LEDGER" "$@" | tr -s ' '; }
march() { retro --all --since 2026-03-01 --until 2026-03-31 "$@"; }
has_line() { # has_line <output> <exact line> <label>
  printf '%s\n' "$1" | grep -qxF -- "$2" || fail "$3: no line [$2] in:
$1"
}
no_row() { # no_row <output> <first word> <label>
  if printf '%s\n' "$1" | grep -q -- "^$2 "; then fail "$3: a [$2] row in:
$1"; fi
}

case_period() {
  local out
  out=$(march) || fail "retro failed"
  has_line "$out" 'developer | m1 3 1 0 1 1 25 20.0 $3.50 1' "all of March"
  has_line "$out" 'investigator | m2 1 0 0 0 0 3 2.0 $0.25 0' "investigator"
  out=$(retro --all --since 2026-03-10 --until 2026-03-31) || fail "retro failed"
  has_line "$out" 'developer | m1 2 1 0 1 0 15 10.0 $2.50 1' "only the later date"
  no_row "$out" investigator "the earlier date"
}

case_fix_per_slice() {
  has_line "$(march)" 'developer slices: 2, fix runs per slice: 0.5' "fix runs per slice"
}

case_events_top() {
  local out
  out=$(march) || fail "retro failed"
  has_line "$out" 'BLOCKED 2' "blocked count"
  has_line "$out" 'QUESTION 1' "question count"
  has_line "$out" 'QUESTION-TIMEOUT 0' "a type without events"
  has_line "$out" " 2x ${BLOCKED_TEXT:0:100}" "top text, cut at 100"
  assert_eq "$(printf '%s\n' "$out" | grep -c 'blocked by worker-guard')" "1" "the top text once"
}

case_two_tasks_one_session() {
  local out
  out=$(march --task a) || fail "retro failed"
  has_line "$out" 'plan 1 15m 0s 5m 0s $1.00' "plan, wait apart"
  has_line "$out" 'build 1 30m 0s - $3.00' "build ends at the next task's mark"
  no_row "$out" review "task b's stage"
  has_line "$out" 'total: $5.75 (commander $4.00, workers $1.75)' "total of task a"
  has_line "$out" 'sub runs (not in usd): 0' "sub runs"
}

case_spanning_stage() {
  local out
  out=$(march) || fail "retro failed"
  no_row "$out" early "a stage that started before the period"
  has_line "$out" 'late 1 2h 30m - $0.40' "a stage that ends after the period, whole"
  assert_contains "$out" "belongs to the period of its start mark" "the period rule"
}

case_interrupted_counted() {
  has_line "$(march)" 'tester | m3 1 0 1 0 0 0 0.0 $0.00 0' "a run-start without a run"
}

case_spill_read() {
  has_line "$(march)" 'STALLED 1' "the ledger.d record"
}

case_no_ledger() {
  assert_exit 3 bash "$RETRO" --all --ledger /nonexistent
}

# the last stage of a session ends at its last record, also a run it started; a sub run, a
# model without a price and a partial commander cost are marked; nothing is written
case_open_stage_and_marks() {
  local d=$TEST_ROOT/retro-fx2 out before
  mkdir -p "$d"
  {
    mark_rec stage 2026-03-05T10:00:00+0200 V a ship 1.00
    mark_rec wait 2026-03-05T10:10:00+0200 V a ship 1.20 | jq -c '.cost_basis = "partial"'
    run_rec run 2026-03-05T08:30:00+0000 s1 rev-1 reviewer m4 a \
      '{"status":"ok","seconds":60,"turns":1,"steers":0,"cost_usd":null,"cost_basis":"sub","cost_incomplete":false,"commander_session":"V"}'
    run_rec run 2026-03-05T08:00:00+0000 s2 rev-2 reviewer m5 a \
      '{"status":"ok","seconds":60,"turns":1,"steers":0,"cost_usd":null,"cost_basis":"none","cost_incomplete":false}'
  } >"$d/ledger.jsonl"
  before=$(ls -R "$d"; cksum "$d/ledger.jsonl")
  out=$(bash "$RETRO" --ledger "$d/ledger.jsonl" --since 2026-03-01 --project proj | tr -s ' ') || fail "retro failed"
  has_line "$out" 'ship 1 10m 0s 20m 0s ~$0.20' "open stage ends at the session's last record"
  has_line "$out" 'reviewer | m4 1 0 0 0 0 1 1.0 sub 0' "sub run"
  has_line "$out" 'reviewer | m5 1 0 0 0 0 1 1.0 ~$0.00 0' "unpriced run"
  has_line "$out" 'total: ~$0.20 (commander ~$0.20, workers ~$0.00)' "total marked"
  has_line "$out" 'sub runs (not in usd): 1' "sub runs counted apart"
  assert_eq "$(ls -R "$d"; cksum "$d/ledger.jsonl")" "$before" "read only"
  out=$(bash "$RETRO" --ledger "$d/ledger.jsonl" --since 2026-03-01 --project other | tr -s ' ') || fail "retro failed"
  no_row "$out" reviewer "another project"
  no_row "$out" ship "another project's stage"
}

# without --since: the 7 days that end today, or at --until
case_default_period() {
  local out today
  today=$(date +%Y-%m-%d)
  out=$(retro --all) || fail "retro failed"
  no_row "$out" 'developer |' "old records are outside the default period"
  assert_contains "$out" ".. $today, all projects" "default period ends today"
  out=$(retro --all --until 2026-03-16) || fail "retro failed"
  has_line "$out" 'retro: 2026-03-10 .. 2026-03-16, all projects' "7 days that end at --until"
  assert_exit 2 bash "$RETRO" --since yesterday
  assert_exit 2 bash "$RETRO" --task
}

# two marks of a session, 10:00 and 10:05, and no stage mark that closes the stage
open_stage_marks() { # open_stage_marks <session>
  mark_rec stage 2026-03-05T10:00:00+0000 "$1" a ship 1.00
  mark_rec resume 2026-03-05T10:05:00+0000 "$1" a ship 1.10
}

# the session went on after its last mark: the cost up to that mark is only a part
case_open_stage_cost_partial() {
  local d=$TEST_ROOT/retro-open-partial out
  mkdir -p "$d"
  {
    open_stage_marks V
    run_rec run 2026-03-05T10:20:00+0000 p1 dev-a developer m1 a \
      "$(done_rec ok 60 1 0 0 false | jq -c '.commander_session = "V"')"
  } >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --all --ledger "$d/ledger.jsonl" --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'ship 1 20m 0s - ~$0.10' "the session went on after its last mark"
  has_line "$out" 'total: ~$0.10 (commander ~$0.10, workers $0.00)' "commander total marked"
}

case_open_stage_exact() {
  local d=$TEST_ROOT/retro-open-exact out
  mkdir -p "$d"
  open_stage_marks W >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --all --ledger "$d/ledger.jsonl" --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'ship 1 5m 0s - $0.10' "nothing after the last mark"
}

case_smoke_excluded() {
  local d=$TEST_ROOT/retro-smoke out smoke='{"project":"agentic-smoke.Ab12Cd"}'
  mkdir -p "$d"
  {
    run_rec run 2026-03-05T10:00:00+0000 k1 dev-a developer m1 a "$(done_rec ok 60 1 0 0.50 false)"
    run_rec run 2026-03-05T10:10:00+0000 k2 smoke developer m1 smoke \
      "$(done_rec ok 60 1 0 0.09 false | jq -c --argjson s "$smoke" '. + $s')"
    event_rec 2026-03-05T10:11:00+0000 BLOCKED smoke 'git commit blocked' |
      jq -c --argjson s "$smoke" '. + $s'
  } >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --all --ledger "$d/ledger.jsonl" --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'developer slices: 1, fix runs per slice: 0.0' "the smoke slice is not counted"
  has_line "$out" 'total: $0.50 (commander $0.00, workers $0.50)' "the smoke cost is not counted"
  has_line "$out" 'BLOCKED 0' "the smoke event is not counted"
  has_line "$out" 'smoke runs (not counted): 1' "smoke runs on their own line"
  out=$(bash "$RETRO" --project proj --ledger "$d/ledger.jsonl" --since 2026-03-01 --until 2026-03-31) ||
    fail "retro failed"
  case $out in
    *'smoke runs'*) fail "a smoke line with a project filter: $out" ;;
  esac
  # the filter keeps the smoke records, so only the filter itself can drop the line
  out=$(bash "$RETRO" --project agentic-smoke.Ab12Cd --ledger "$d/ledger.jsonl" --since 2026-03-01 \
    --until 2026-03-31) || fail "retro failed"
  case $out in
    *'smoke runs'*) fail "a smoke line with the smoke project as filter: $out" ;;
  esac
}

# the hook prefix goes before the cut, so the reason stays
case_blocked_prefix_stripped() {
  local d=$TEST_ROOT/retro-blocked out
  mkdir -p "$d"
  event_rec 2026-03-05T10:00:00+0000 BLOCKED a \
    'Bash git commit --allow-empty -m smoke -> PreToolUse:Bash hook error: [/Users/x/plugins/waw/scripts/hooks/worker-guard.sh]: worker-guard (developer): blocked git commit. Git belongs to the commander: report' \
    >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --all --ledger "$d/ledger.jsonl" --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" ' 1x Bash git commit --allow-empty -m smoke -> worker-guard (developer): blocked git commit. Git belongs' \
    "prefix removed, cut at 100, no trailing space"
}

# retro_in <dir> <args>: retro.sh called in that directory, over the two-project ledger of
# case_project_from_dir, or over $RETRO_IN_LEDGER
retro_in() {
  local dir=$1
  shift
  (cd "$dir" && bash "$RETRO" --ledger "${RETRO_IN_LEDGER:-$TEST_ROOT/retro-proj/ledger.jsonl}" \
    --since 2026-03-01 --until 2026-03-31 "$@" | tr -s ' ')
}

# CLAUDE.md only at the repository root, retro called below it and from a linked worktree
case_project_from_repo_root() {
  local d=$TEST_ROOT/retro-root out dir
  local head='retro: 2026-03-01 .. 2026-03-31, project rootproj (from CLAUDE.md; all projects: --all)'
  local RETRO_IN_LEDGER=$d/ledger.jsonl
  mkdir -p "$d"
  git init -q "$d/rootproj" || fail "git init failed"
  : >"$d/rootproj/CLAUDE.md"
  git -C "$d/rootproj" add CLAUDE.md || fail "git add failed"
  git -C "$d/rootproj" -c user.name=t -c user.email=t@t commit -q -m init || fail "git commit failed"
  git -C "$d/rootproj" worktree add -q ../rootproj-wt || fail "git worktree add failed"
  mkdir -p "$d/rootproj/sub/deeper"
  {
    run_rec run 2026-03-05T10:00:00+0000 g1 dev-a developer m1 a \
      "$(done_rec ok 60 1 0 0.50 false | jq -c '.project = "rootproj"')"
    run_rec run 2026-03-05T10:10:00+0000 g2 dev-a developer m2 a \
      "$(done_rec ok 60 1 0 0.25 false | jq -c '.project = "other"')"
  } >"$d/ledger.jsonl"
  for dir in rootproj/sub/deeper rootproj-wt; do
    out=$(retro_in "$d/$dir") || fail "retro failed in $dir"
    has_line "$out" "$head" "$dir: header"
    has_line "$out" 'developer | m1 1 0 0 0 0 1 1.0 $0.50 0' "$dir: the repository's run"
    no_row "$out" 'developer | m2' "$dir: another project's run"
  done
}

case_project_from_dir() {
  local d=$TEST_ROOT/retro-proj out head='retro: 2026-03-01 .. 2026-03-31'
  mkdir -p "$d/proj" "$d/plain"
  : >"$d/proj/AGENTS.md"
  {
    run_rec run 2026-03-05T10:00:00+0000 q1 dev-a developer m1 a "$(done_rec ok 60 1 0 0.50 false)"
    run_rec run 2026-03-05T10:10:00+0000 q2 dev-a developer m2 a \
      "$(done_rec ok 60 1 0 0.25 false | jq -c '.project = "other"')"
  } >"$d/ledger.jsonl"
  out=$(retro_in "$d/proj") || fail "retro failed"
  has_line "$out" "$head, project proj (from AGENTS.md; all projects: --all)" "header, from the directory"
  has_line "$out" 'developer | m1 1 0 0 0 0 1 1.0 $0.50 0' "the project's run"
  no_row "$out" 'developer | m2' "another project's run"
  out=$(retro_in "$d/proj" --all) || fail "retro failed"
  has_line "$out" "$head, all projects" "header with --all"
  has_line "$out" 'developer | m1 1 0 0 0 0 1 1.0 $0.50 0' "--all: proj"
  has_line "$out" 'developer | m2 1 0 0 0 0 1 1.0 $0.25 0' "--all: other"
  out=$(retro_in "$d/plain") || fail "retro failed"
  has_line "$out" "$head, all projects" "header outside a project"
  has_line "$out" 'developer | m1 1 0 0 0 0 1 1.0 $0.50 0' "outside a project: proj"
  has_line "$out" 'developer | m2 1 0 0 0 0 1 1.0 $0.25 0' "outside a project: other"
  out=$(retro_in "$d/proj" --project other) || fail "retro failed"
  has_line "$out" "$head, project other" "--project wins"
  has_line "$out" 'developer | m2 1 0 0 0 0 1 1.0 $0.25 0' "--project: its run"
  no_row "$out" 'developer | m1' "--project: not the directory's run"
}

case_project_and_all_usage() {
  bash "$RETRO" --ledger "$LEDGER" --all >/dev/null || fail "--all alone is not usage"
  assert_exit 2 bash "$RETRO" --ledger "$LEDGER" --project proj --all
  assert_exit 2 bash "$RETRO" --ledger "$LEDGER" --all --project proj
  # an option is not another option's value
  assert_exit 2 bash "$RETRO" --ledger "$LEDGER" --project --all
  assert_exit 2 bash "$RETRO" --ledger "$LEDGER" --task --all
}

case_fix_distribution() {
  has_line "$(march)" 'slices by fix runs: 0: 1, 1: 1, 2: 0, 3+: 0' "distribution"
}

case_question_causes() {
  local out
  out=$(march) || fail "retro failed"
  has_line "$out" ' needs a file outside its slice: 0' "outside"
  has_line "$out" ' brief or plan contradicts the code: 0' "contradicts"
  has_line "$out" ' checks red before the slice: 0' "red before"
  has_line "$out" ' other: 1' "other"
  assert_eq "$(printf '%s\n' "$out" | grep -c 'Edit string not found')" "0" "no FAILING, no causes"
}

case_causes() {
  local d=$FX/causes out last='3 failed tool calls in a row; last:'
  mkdir -p "$d"
  {
    event_rec 2026-03-02T10:00:00+0000 QUESTION a 'S12 needs ui/Icon.tsx (not owned) for a 40px size'
    event_rec 2026-03-02T10:01:00+0000 QUESTION a 'Brief contradiction: the interface says chapterId uses idSchema'
    event_rec 2026-03-02T10:02:00+0000 QUESTION a 'pnpm typecheck fails in 2 committed tests, not in my code'
    event_rec 2026-03-02T10:03:00+0000 QUESTION a 'which one?'
    event_rec 2026-03-02T10:04:00+0000 FAILING a \
      "$last Edit a.ts -> <tool_use_error>String to replace not found in file."
    event_rec 2026-03-02T10:05:00+0000 FAILING a \
      "$last Write b.ts -> File has not been read yet. Read it first before writing to it."
    event_rec 2026-03-02T10:06:00+0000 FAILING a \
      "$last Grep x -> <tool_use_error>Error: No such tool available: Grep."
    event_rec 2026-03-02T10:07:00+0000 FAILING a \
      "$last Bash pnpm view x -> Exit code 1 getaddrinfo ENOTFOUND registry.npmjs.org"
    event_rec 2026-03-02T10:08:00+0000 FAILING a \
      "$last Bash cat ~/.ssh/x -> Operation not permitted"
    event_rec 2026-03-02T10:09:00+0000 FAILING a \
      "$last Bash pnpm exec biome check -> Exit code 1 [WARN] Issue while reading \"/Users/u/.npmrc\". Operation not permitted (os error 1) a.ts format"
  } >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --ledger "$d/ledger.jsonl" --all --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'QUESTION 4' "question count"
  has_line "$out" ' needs a file outside its slice: 1' "outside"
  has_line "$out" ' brief or plan contradicts the code: 1' "contradicts"
  has_line "$out" ' checks red before the slice: 1' "red before"
  has_line "$out" 'FAILING 6' "failing count"
  has_line "$out" ' Edit string not found: 1' "edit"
  has_line "$out" ' file not read: 1' "not read"
  has_line "$out" ' tool not available: 1' "tool"
  has_line "$out" ' sandbox or permission denied: 1' "sandbox"
  has_line "$out" ' network: 1' "network"
  assert_eq "$(printf '%s\n' "$out" | grep -cx ' other: 1')" "2" "one other QUESTION, one other FAILING"
}

case_projects() {
  local d=$FX/projects out
  mkdir -p "$d"
  {
    run_rec run 2026-03-05T10:00:00+0000 j1 dev-x developer m1 a "$(done_rec ok 60 1 0 1.00 false)" |
      jq -c '.project = "p2"'
    run_rec run 2026-03-05T10:10:00+0000 j2 dev-x-fix1 developer m1 a "$(done_rec ok 60 1 0 1.00 false)" |
      jq -c '.project = "p2"'
    event_rec 2026-03-05T10:11:00+0000 BLOCKED a 'git commit blocked' | jq -c '.project = "p2"'
    run_rec run 2026-03-05T10:20:00+0000 j3 smoke developer m1 smoke "$(done_rec ok 60 1 0 0.09 false)" |
      jq -c '.project = "agentic-smoke.abc"'
    run_rec run 2026-03-05T10:30:00+0000 j4 dev-a developer m1 a "$(done_rec ok 60 1 0 0.50 false)"
  } >"$d/ledger.jsonl"
  out=$(bash "$RETRO" --ledger "$d/ledger.jsonl" --all --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'projects' "section"
  has_line "$out" 'PROJECT RUNS SLICES FIX/SLICE QUESTION FAILING BLOCKED USD' "header"
  has_line "$out" 'p2 2 1 1.0 0 0 1 $2.00' "p2 row"
  no_row "$out" 'agentic-smoke[^ ]*' "smoke project"
  out=$(bash "$RETRO" --ledger "$d/ledger.jsonl" --project p2 --since 2026-03-01 --until 2026-03-31) ||
    fail "retro failed"
  if printf '%s\n' "$out" | grep -qx 'projects'; then fail "a projects section with --project: $out"; fi
}

case_projects_march() {
  has_line "$(march)" 'proj 5 2 0.5 1 0 2 $3.75' "project row"
}

# attack.sh's calls and the verifier's verdicts on them, from a ledger of their own
case_cross_review() {
  local l=$FX/cross/ledger.jsonl out
  mkdir -p "$FX/cross"
  att() { # att <t> <task> <role> <status> <provider|-> <further fields>
    jq -nc --arg t "$1" --arg task "$2" --arg role "$3" --arg s "$4" --arg p "$5" --argjson more "$6" \
      '{v: 1, kind: "attack", t: $t, project: "proj", task: $task, role: $role, status: $s,
        provider: (if $p == "-" then null else $p end), model: (if $p == "-" then null else "m" end),
        seconds: 120} + $more'
  }
  {
    att 2026-03-02T10:00:00+0000 a review answered codex \
      '{"findings":3,"blockers":2,"non_blockers":1,"attempts":[{"provider":"codex","result":"answered"}]}'
    att 2026-03-03T10:00:00+0000 b review partial opencode \
      '{"coverage":"partial","findings":1,"blockers":0,"non_blockers":1,"attempts":[{"provider":"codex","result":"timed out after 600s"},{"provider":"opencode","result":"answered"}]}'
    att 2026-03-04T10:00:00+0000 b decide failed - \
      '{"decisions":2,"attempts":[{"provider":"codex","result":"call failed: limit"},{"provider":"gateway","result":"no key in the keychain item k"},{"provider":"claude","result":"not authorized"}]}'
    # decide exits 0 on partial coverage: its status is answered
    att 2026-03-04T11:00:00+0000 b decide answered codex '{"coverage":"partial","decisions":1,"attempts":[{"provider":"codex","result":"answered"}]}'
    att 2026-02-20T10:00:00+0000 c review answered codex '{"findings":9,"blockers":9,"non_blockers":0}'
    run_rec run 2026-03-02T12:00:00+0000 v1 verify-1 verifier m4 a \
      '{"status":"ok","seconds":60,"verdicts":[{"source":"review","severity":"blocker","verdict":"real"},{"source":"review","severity":"blocker","verdict":"not-real"},{"source":"review","severity":"non-blocker","verdict":"real"},{"source":"tester","severity":"none","verdict":"real"}]}'
    # a verdict with no call before it
    run_rec run 2026-03-05T12:00:00+0000 v2 verify-1 verifier m4 d \
      '{"status":"ok","seconds":60,"verdicts":[{"source":"security","severity":"blocker","verdict":"unsure"}]}'
  } >"$l"
  out=$(bash "$RETRO" --ledger "$l" --all --since 2026-03-01 --until 2026-03-31 | tr -s ' ') ||
    fail "retro failed"
  has_line "$out" 'ROLE | PROVIDER:MODEL CALLS PARTIAL FALLBACK MINUTES FINDINGS BLOCKERS JUDGED REAL REAL-BLOCKERS' "cross-review header"
  has_line "$out" 'review | codex:m 1 0 0 2.0 3 2 3 2 1/2' "codex row, the call before the period not in it"
  has_line "$out" 'review | opencode:m 1 1 1 2.0 1 0 0 0 0/0' "partial after a fallback"
  has_line "$out" 'decide | none 1 0 0 2.0 - - 0 0 0/0' "no provider answered"
  has_line "$out" 'security | ? 0 0 0 0.0 0 0 1 0 0/1' "a verdict without its call"
  has_line "$out" 'decide | codex:m 1 1 0 2.0 - - 0 0 0/0' "a partial decide"
  has_line "$out" ' codex: 2 (call failed 1, timed out 1)' "skipped providers"
  has_line "$out" ' gateway: 1 (no key 1)' "a missing key"
  has_line "$out" ' claude: 1 (not authorized 1)' "not authorized"
  out=$(bash "$RETRO" --ledger "$l" --all --since 2026-03-01 --until 2026-03-31 --task b | tr -s ' ')
  no_row "$out" 'review | codex' "--task"
  out=$(march)
  has_line "$out" 'no calls' "a ledger without calls"
}

case_period
case_fix_per_slice
case_fix_distribution
case_question_causes
case_causes
case_projects
case_projects_march
case_events_top
case_two_tasks_one_session
case_spanning_stage
case_interrupted_counted
case_spill_read
case_no_ledger
case_open_stage_and_marks
case_default_period
case_open_stage_cost_partial
case_open_stage_exact
case_smoke_excluded
case_blocked_prefix_stripped
case_project_from_dir
case_project_from_repo_root
case_project_and_all_usage
case_cross_review
printf 'retro.test.sh: all twenty-three cases passed\n'
