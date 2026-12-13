#!/usr/bin/env bash
# tests/verifier-role.test.sh — the verifier role's schema and prompt: the required report
# fields and verdicts, the strict Codex copy of the schema builds, and the role text names what
# it relies on. Sourced by tests/run.sh (SETUP_UNDER_TEST, fail).
set -u

SCHEMA=$SETUP_UNDER_TEST/schemas/verifier.json
ROLE_TEXT=$SETUP_UNDER_TEST/roles/verifier.md

case_schema() {
  jq -e '.required == ["summary","verdicts","criteria","fix_briefs","files_written","open_questions"]' \
    "$SCHEMA" >/dev/null || fail "schemas/verifier.json: wrong required fields"
  jq -e '.properties.verdicts.items.properties.verdict.enum == ["real","not-real","unsure"]' \
    "$SCHEMA" >/dev/null || fail "schemas/verifier.json: wrong verdict enum"
  jq -e '.properties.verdicts.items | (.required | index("severity")) != null
      and .properties.severity.enum == ["blocker","non-blocker","none"]' \
    "$SCHEMA" >/dev/null || fail "schemas/verifier.json: no required severity of a verdict"
}

case_schema_strict_ok() {
  jq -f "$SETUP_UNDER_TEST/lib/strict-schema.jq" "$SCHEMA" >/dev/null ||
    fail "strict-schema.jq fails on schemas/verifier.json"
}

case_role_text() {
  local word
  for word in 'You change no code' 'file:line' 'small-exact-fix' 'Files you own' 'handoff'; do
    grep -qF -- "$word" "$ROLE_TEXT" || fail "scripts/roles/verifier.md lacks '$word'"
  done
}

case_schema
case_schema_strict_ok
case_role_text
printf 'verifier-role.test.sh: all three cases passed\n'
