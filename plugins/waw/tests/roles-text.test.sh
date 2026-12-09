#!/usr/bin/env bash
# tests/roles-text.test.sh — the role prompts of the developer, investigator and verifier: tests
# first only where behaviour changes, the slice-size experiment marker, one triage layer (the
# verifier is not spot-checked on every verdict), no fixed order of work in the developer role.
# Sourced by tests/run.sh (SETUP_UNDER_TEST, fail).
set -u

ROLES=$SETUP_UNDER_TEST/roles

has() { # has <file> <text>
  grep -qF -- "$2" "$ROLES/$1" || fail "scripts/roles/$1 lacks '$2'"
}

lacks() { # lacks <file> <text>
  if grep -qF -- "$2" "$ROLES/$1"; then fail "scripts/roles/$1 still has '$2'"; fi
}

case_tests_first_scoped() {
  local word
  for word in 'behaviour' 'prompt or rule text' 'configs' 'what proves it'; do
    has developer.md "$word"
  done
  has investigator.md 'prompt or rule text'
  has verifier.md 'prompt or rule text'
}

case_slice_size_experiment() {
  local file
  for file in investigator.md verifier.md; do
    has "$file" '~600'
    has "$file" 'experiment since 2026-12-09'
    lacks "$file" '~300 changed'
    lacks "$file" '(~300 lines)'
  done
}

case_verifier_one_layer() {
  lacks verifier.md 'spot-check'
  has verifier.md 're-checks only a few'
}

case_developer_no_fixed_order() {
  lacks developer.md 'in this order'
  lacks developer.md 'to the end before touching anything'
}

case_tests_first_scoped
case_slice_size_experiment
case_verifier_one_layer
case_developer_no_fixed_order
printf 'roles-text.test.sh: all four cases passed\n'
