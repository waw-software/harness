#!/usr/bin/env bash
# tests/ship-flow.test.sh — the ship skill and the investigator's role and schema name the
# drafted slice briefs, the verifier, 'agent.sh check' and the resume from a handoff file.
# Sourced by tests/run.sh (TEST_ROOT, SETUP_UNDER_TEST, fail, assert_contains).
set -u

SKILL=$SETUP_UNDER_TEST/../skills/ship/SKILL.md

has() { # has <file> <words>...
  local file=$1 words
  shift
  for words in "$@"; do
    grep -qF -- "$words" "$file" || fail "${file#"$SETUP_UNDER_TEST"/} lacks '$words'"
  done
}

# --- cases

case_investigator_drafts_briefs() {
  has "$SETUP_UNDER_TEST/roles/investigator.md" 'Slice briefs' 'briefs/dev-' 'Files you own' \
    'Done when'
  jq -e '.properties.plan.properties.slices.items.properties.brief.type == "string"' \
    "$SETUP_UNDER_TEST/schemas/investigator.json" >/dev/null ||
    fail "schemas/investigator.json: a slice has no string property 'brief'"
}

case_ship_uses_drafts() {
  has "$SKILL" 'briefs/dev-<slice>.md' 'correct it'
}

case_ship_verifier() {
  grep -qE -- '--role verifier|verify-1' "$SKILL" ||
    fail "skills/ship/SKILL.md names neither '--role verifier' nor 'verify-1'"
  has "$SKILL" 'act on its verdicts' 'handoff.md' 'one-to-one'
  ! grep -qF -- 'Spot-check every verdict' "$SKILL" ||
    fail "skills/ship/SKILL.md still re-checks every verdict"
}

case_ship_check() {
  has "$SKILL" 'agent.sh check <dir>/agents <name>'
}

case_ship_resume() {
  local section handoff done_mark
  has "$SKILL" 'resume <' 'stage.sh handoff-check' 'never a name from the file'
  section=$(awk '/^## 7\. / {f = 1; print; next} /^## / {f = 0} f' "$SKILL")
  handoff=$(printf '%s\n' "$section" | grep -nF -- 'handoff.md' | head -n 1 | cut -d: -f1)
  done_mark=$(printf '%s\n' "$section" | grep -nF -- 'stage.sh done --task <slug>' |
    head -n 1 | cut -d: -f1)
  [ -n "$handoff" ] || fail "skills/ship/SKILL.md §7 lacks 'handoff.md'"
  [ -n "$done_mark" ] || fail "skills/ship/SKILL.md §7 lacks 'stage.sh done --task <slug>'"
  [ "$handoff" -lt "$done_mark" ] ||
    fail "skills/ship/SKILL.md §7: 'stage.sh done' comes before the update of handoff.md"
}

case_ship_words() {
  local count
  count=$(wc -w <"$SKILL" | tr -d ' ')
  [ "$count" -le 2300 ] ||
    fail "skills/ship/SKILL.md has $count words, at most 2300 allowed"
}

case_ship_slice_experiment() {
  has "$SKILL" '~600' 'experiment since 2026-12-09'
  ! grep -qF -- '~300' "$SKILL" || fail "skills/ship/SKILL.md still says ~300"
}

case_ship_investigator_when() {
  has "$SKILL" 'unfamiliar'
  ! grep -qF -- 'Triaging yourself:' "$SKILL" ||
    fail "skills/ship/SKILL.md still has its own 'Triaging yourself:' text"
}

case_brainstorm_reads_code() {
  ! grep -qF -- 'rather than reading around yourself' "$SETUP_UNDER_TEST/../skills/brainstorm/SKILL.md" ||
    fail "skills/brainstorm/SKILL.md still forbids reading the code yourself"
}

case_investigator_drafts_briefs
case_ship_uses_drafts
case_ship_verifier
case_ship_check
case_ship_resume
case_ship_words
case_ship_slice_experiment
case_ship_investigator_when
case_brainstorm_reads_code
printf 'ship-flow.test.sh: all nine cases passed\n'
