#!/usr/bin/env bash
# tests/verifier-config.test.sh — agent.sh knows the verifier role: its own config keys, else the
# investigator's model and route. No worker is started. Sourced by tests/run.sh (TEST_ROOT,
# SETUP_UNDER_TEST, fail, assert_*).
set -u

AGENT=$SETUP_UNDER_TEST/agent.sh
CONF=$TEST_ROOT/verifier-config

base_config() {
  cat >"$CONF" <<'EOF'
AGENT_INVESTIGATOR_MODEL="inv-model"
AGENT_INVESTIGATOR_ROUTE="anthropic"
AGENT_DEVELOPER_MODEL="dev-model"
AGENT_DEVELOPER_ROUTE="nexos"
AGENT_REVIEWER_MODEL="rev-model"
AGENT_REVIEWER_ROUTE="nexos"
AGENT_TESTER_MODEL="test-model"
AGENT_TESTER_ROUTE="nexos"
EOF
}

verifier_line() { # model and route of the verifier in `models --tsv`
  WAW_CONFIG=$CONF bash "$AGENT" models --tsv | awk -F'\t' '$1 == "verifier" { print $2 " " $3 }'
}

case_verifier_defaults_to_investigator() {
  base_config
  assert_eq "$(verifier_line)" "inv-model anthropic" "verifier without its own keys"
}

case_verifier_own_config() {
  base_config
  printf 'AGENT_VERIFIER_MODEL="claude-opus-5-5"\nAGENT_VERIFIER_ROUTE="codex"\n' >>"$CONF"
  assert_eq "$(verifier_line)" "claude-opus-5-5 codex" "verifier with its own keys"
  base_config
  printf 'AGENT_VERIFIER_MODEL="claude-opus-5-5"\n' >>"$CONF"
  assert_eq "$(verifier_line)" "claude-opus-5-5 anthropic" "own model, the investigator's route"
  base_config
  printf 'AGENT_VERIFIER_ROUTE="codex"\n' >>"$CONF"
  assert_eq "$(verifier_line)" "inv-model codex" "own route, the investigator's model"
}

case_verifier_role_accepted() {
  local rc=0 err
  base_config
  err=$(WAW_CONFIG=$CONF bash "$AGENT" run --role verifier --brief "$TEST_ROOT/no-brief" --out x 2>&1) || rc=$?
  assert_eq "$rc" 2 "exit with a missing brief"
  assert_contains "$err" "--brief: cannot read" "the verifier role passes the role check"
  rc=0
  err=$(WAW_CONFIG=$CONF bash "$AGENT" run --role nobody --brief "$TEST_ROOT/no-brief" --out x 2>&1) || rc=$?
  assert_eq "$rc" 2 "exit with an unknown role"
  assert_contains "$err" "--role must be one of: investigator developer reviewer tester verifier" "the role list"
}

case_verifier_defaults_to_investigator
case_verifier_own_config
case_verifier_role_accepted
printf 'verifier-config.test.sh: all three cases passed\n'
