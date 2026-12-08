#!/usr/bin/env bash
# tests/agent-check.test.sh — lib/check.sh, what a finished worker delivered: the report's
# status, failed commands, concerns and out-of-scope needs, the files its brief owns against
# the worktree's changes, the diff --stat of the owned files and the next step. Sourced by
# tests/run.sh (TEST_ROOT, SETUP_UNDER_TEST, fail, assert_eq, assert_contains, assert_exit).
set -u

CHECK=$SETUP_UNDER_TEST/lib/check.sh
WT=$TEST_ROOT/wt
RD=$WT/.ship/t/agents
OUT=''

fixture() { # a fresh worktree with a finished developer run dev-a
  rm -rf "$WT"
  mkdir -p "$WT/src" "$RD"
  git -C "$WT" init -q
  printf 'a\n' >"$WT/a.txt"
  printf 'b\n' >"$WT/src/b.sh"
  printf 'other\n' >"$WT/src/other.sh"
  git -C "$WT" add a.txt src
  git -C "$WT" commit -qm one

  cat >"$RD/dev-a.brief.md" <<'EOF'
## 3. Files you own
- `src/b.sh`
- `src/new.sh`
## 4. Interfaces
- uses `src/other.sh` (not yours)
EOF
  cat >"$RD/dev-a.result.json" <<'EOF'
{"status":"done","summary":"s","files_changed":[{"path":"src/b.sh","change":"x"},{"path":"src/gone.sh","change":"y"}],"commands_run":[{"command":"bash t.sh","result":"pass"},{"command":"bash u.sh","result":"fail","note":"exit 1"}],"out_of_scope_needs":[],"concerns":["c1"]}
EOF
  printf 'started\tname\tsession\trole\tmodel\tstatus\tturns\tseconds\tin_tokens\tout_tokens\tcost_estimate_usd\tuncached_in\tcache_read\tcache_write\n' >"$RD/runs.tsv"
  printf '2026-12-08T10:00:00Z\tdev-a\tS-1\tdeveloper\tm\tok\t3\t10\t1\t1\t0\t0\t0\t0\n' >>"$RD/runs.tsv"
  {
    printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"1","name":"Write","input":{"file_path":"%s/src/new.sh"}}]}}\n' "$WT"
    printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"2","name":"Edit","input":{"file_path":"%s/a.txt"}}]}}\n' "$WT"
  } >"$RD/dev-a.jsonl"

  printf 'b changed\n' >"$WT/src/b.sh"
  printf '1\n2\n3\n' >"$WT/src/new.sh"
  printf 'a changed\n' >"$WT/a.txt"
  printf 'z\n' >"$WT/z.txt"
}

check() { # check [args...]: run on dev-a of the fixture, the output in OUT
  OUT=$(bash "$CHECK" "$RD" dev-a --cwd "$WT" 2>&1) || fail "check.sh failed ($?): $OUT"
}

has() { printf '%s\n' "$OUT" | grep -qxF -- "$1" || fail "no line [$1] in:
$OUT"; }
lacks() { case $OUT in *"$1"*) fail "unwanted [$1] in:
$OUT" ;; esac; }

# --- cases

case_check_header() {
  fixture
  check
  has 'check dev-a (developer, run ok, session S-1)'
  has 'status: done'

  # the last run line of the name wins; no line at all: unknowns
  printf '2026-12-08T11:00:00Z\tdev-a\tS-2\tdeveloper\tm\tfailed\t3\t10\t1\t1\t0\t0\t0\t0\n' >>"$RD/runs.tsv"
  printf '{"error":"no structured report: x"}\n' >"$RD/dev-a.result.json"
  check
  has 'check dev-a (developer, run failed, session S-2)'
  has 'error: no structured report: x'
  has 'commands: 0 pass, 0 fail'
  has 'concerns: 0'
  has 'out_of_scope_needs: 0'
  rm "$RD/runs.tsv"
  check
  has 'check dev-a (?, run ?, session -)'
}

case_check_commands_and_concerns() {
  fixture
  check
  has 'commands: 1 pass, 1 fail'
  has '  FAIL bash u.sh -- exit 1'
  has 'concerns: 1'
  has '  - c1'
  has 'out_of_scope_needs: 0'

  local long
  long=$(printf '%0250d' 0)
  jq -n --arg long "$long" '{status: "partial",
    commands_run: [{command: "make\nall", result: "fail"}],
    concerns: [range(23) | "c\(. + 100)"], out_of_scope_needs: [$long]}' >"$RD/dev-a.result.json"
  check
  has '  FAIL make all'
  has 'concerns: 23'
  has '  - c119'
  lacks '  - c120'
  has '  ... 3 more'
  has "  - ${long:0:200}"
}

case_check_scope() {
  fixture
  check
  has "owned: 2 files ($RD/dev-a.brief.md)"
  has 'worktree changes: 4'
  has '  owned    src/b.sh'
  has '  owned    src/new.sh'
  has '  OUTSIDE  a.txt'
  has '  other    z.txt'
  has '  missing  src/gone.sh'
  printf '%s\n' "$OUT" | grep -v '^owned: ' | grep -qF '.ship/' && fail "a .ship/ path is listed:
$OUT"
  printf '%s\n' "$OUT" | grep -v '^check ' | grep -qiwE 'ok|clean|all good' && fail "says ok:
$OUT"
  return 0
}

case_check_rename_and_links() {
  fixture
  git -C "$WT" mv src/other.sh src/moved.sh
  # a worktree reached through a symlink: the log's paths carry the link
  ln -sfn "$WT" "$TEST_ROOT/link"
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"3","name":"NotebookEdit","input":{"notebook_path":"%s/z.txt"}}]}}\nnot json\n' "$TEST_ROOT/link" >>"$RD/dev-a.jsonl"
  OUT=$(bash "$CHECK" "$RD" dev-a --cwd "$TEST_ROOT/link/src" 2>&1) || fail "check.sh failed: $OUT"
  has '  other    src/moved.sh'
  has '  OUTSIDE  z.txt'
  lacks '  other    src/other.sh'
}

case_check_diffstat() {
  fixture
  check
  printf '%s\n' "$OUT" | grep -q 'src/b.sh *|' || fail "no diff --stat line of src/b.sh:
$OUT"
  printf '%s\n' "$OUT" | grep -q 'a\.txt *|' && fail "diff --stat of a file not owned:
$OUT"
  has ' new src/new.sh (3 lines)'
  has 'next: read the diff: git diff HEAD -- src/b.sh; and the new files: src/new.sh'

  rm "$WT/src/new.sh"
  check
  has 'next: read the diff: git diff HEAD -- src/b.sh'
}

case_check_staged_only() {
  fixture
  rm "$WT/src/new.sh"
  git -C "$WT" add src/b.sh
  check
  has '  owned    src/b.sh'
  printf '%s\n' "$OUT" | grep -q 'src/b.sh *|' || fail "no diff --stat line of the staged src/b.sh:
$OUT"
  has 'next: read the diff: git diff HEAD -- src/b.sh'
}

case_check_no_commits() {
  fixture
  rm -rf "$WT/.git" "$WT/src/new.sh"
  git -C "$WT" init -q
  git -C "$WT" add src/b.sh
  check
  local empty
  empty=$(git -C "$WT" hash-object -t tree /dev/null)
  printf '%s\n' "$OUT" | grep -q 'src/b.sh *|' || fail "no diff --stat line of src/b.sh:
$OUT"
  has "next: read the diff: git diff $empty -- src/b.sh"
}

case_check_only_new_files() {
  fixture
  git -C "$WT" checkout -q -- src/b.sh
  check
  has 'next: read the new files: src/new.sh'
  rm "$WT/src/new.sh"
  check
  has 'next: no owned file changed'
}

case_check_no_brief() {
  fixture
  rm "$RD/dev-a.brief.md"
  check
  has 'owned: unknown (no brief)'
  has '  touched  a.txt'
  has '  other    z.txt'
  lacks 'OUTSIDE'
  has 'next: no owned file changed'
}

case_check_glob() {
  fixture
  cat >"$RD/dev-a.brief.md" <<EOF
# Brief
### You May Write
\`\`\`
# a comment in a fence, not a heading
\`\`\`
#### detail
- \`src/*.sh\`, not \`a b.txt\`, not \`word\`
- \`$WT/z.txt\` and \`.ship/t/notes.md\`
## Next
- \`a.txt\`
EOF
  check
  has "owned: 2 files ($RD/dev-a.brief.md)"
  has '  owned    src/b.sh'
  has '  owned    src/new.sh'
  has '  owned    z.txt'
  has '  OUTSIDE  a.txt'
}

case_check_same_time_not_owned() {
  fixture
  cat >"$RD/dev-a.brief.md" <<'EOF'
## 3. Files you own
- `src/b.sh`
- `src/new.sh`

At the same time: dev-x changes `a.txt` and
`z.txt`.
## 4. Interfaces
- uses `src/other.sh` (not yours)
EOF
  check
  has "owned: 2 files ($RD/dev-a.brief.md)"
  has '  OUTSIDE  a.txt'
  has '  other    z.txt'

  # a list item in any case; the paragraph ends at a blank line
  cat >"$RD/dev-a.brief.md" <<'EOF'
## Files you own
  - at THE same time dev-x changes `a.txt`

- `src/b.sh`
- `src/new.sh`
EOF
  check
  has "owned: 2 files ($RD/dev-a.brief.md)"
  has '  owned    src/b.sh'
  has '  OUTSIDE  a.txt'
}

case_check_missing_report() {
  fixture
  rm "$RD/dev-a.result.json"
  assert_exit 3 bash "$CHECK" "$RD" dev-a --cwd "$WT" 2>"$TEST_ROOT/err"
  assert_contains "$(cat "$TEST_ROOT/err")" 'no report'
  printf 'not json\n' >"$RD/dev-a.result.json"
  assert_exit 3 bash "$CHECK" "$RD" dev-a --cwd "$WT" 2>"$TEST_ROOT/err"
  assert_contains "$(cat "$TEST_ROOT/err")" 'no report'
  fixture
  assert_exit 3 bash "$CHECK" "$RD" dev-a --cwd "$TEST_ROOT/home" 2>"$TEST_ROOT/err"
  assert_contains "$(cat "$TEST_ROOT/err")" 'not in a git work tree'
}

case_check_usage() {
  fixture
  assert_exit 2 bash "$CHECK" 2>/dev/null
  assert_exit 2 bash "$CHECK" "$RD" 2>/dev/null
  assert_exit 2 bash "$CHECK" "$RD" dev-a extra 2>/dev/null
  assert_exit 2 bash "$CHECK" "$RD" dev-a --cwd 2>/dev/null
  # --cwd defaults to the current directory
  OUT=$(cd "$WT" && bash "$CHECK" .ship/t/agents dev-a) || fail "check.sh without --cwd failed"
  has '  owned    src/b.sh'
}

case_check_header
case_check_commands_and_concerns
case_check_scope
case_check_rename_and_links
case_check_diffstat
case_check_staged_only
case_check_no_commits
case_check_only_new_files
case_check_no_brief
case_check_glob
case_check_same_time_not_owned
case_check_missing_report
case_check_usage
printf 'agent-check.test.sh: all cases passed\n'
