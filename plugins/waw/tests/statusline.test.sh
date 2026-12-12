#!/usr/bin/env bash
# tests/statusline.test.sh — the context part of statusline.sh.
# Sourced by tests/run.sh into a fresh subshell: TEST_ROOT, SETUP_UNDER_TEST and
# the runner helpers (fail, assert_eq, assert_contains, assert_exit) exist here.
# used_percentage is of the auto-compact limit, so the token figure comes from
# current_usage and the limit from tokens / percentage, never from the window size.
set -u

STATUSLINE=$SETUP_UNDER_TEST/../statusline.sh

# ctx_of <context_window json>: the context part of the line, colours stripped
ctx_of() {
  local line
  line=$(printf '{"context_window":%s}' "$1" |
    WAW_HOME=$TEST_ROOT/waw CLAUDE_CONFIG_DIR=$TEST_ROOT/home bash "$STATUSLINE" |
    LC_ALL=C sed $'s/\033\\[[0-9;]*m//g')
  printf '%s' "${line%% │ *}"
}

usage='"current_usage":{"input_tokens":600,"output_tokens":900,"cache_creation_input_tokens":2000,"cache_read_input_tokens":85000}'

# 87.6k in context, 22 % of a ~400k auto-compact limit, 1M window: not 220k/1M
assert_eq "$(ctx_of '{"used_percentage":22,"context_window_size":1000000,'"$usage"'}')" \
  "▰▰▱▱▱▱▱▱▱▱ 22% 87k/398k" "1M window, auto-compact limit"

# the old meaning (percentage of the window) still reads right
assert_eq "$(ctx_of '{"used_percentage":43.8,"context_window_size":200000,'"$usage"'}')" \
  "▰▰▰▰▱▱▱▱▱▱ 43% 87k/200k" "200k window"

# below 10 % the derived limit is too coarse: tokens only
assert_eq "$(ctx_of '{"used_percentage":4,"context_window_size":1000000,"current_usage":{"input_tokens":5000,"cache_read_input_tokens":11000}}')" \
  "▱▱▱▱▱▱▱▱▱▱ 4% 16k" "low percentage"

# no usage yet, after /compact (all zeros), or of an unexpected shape: the percentage only
for cu in null '{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}' '"x"'; do
  assert_eq "$(ctx_of '{"used_percentage":12,"context_window_size":1000000,"current_usage":'"$cu"'}')" \
    "▰▱▱▱▱▱▱▱▱▱ 12%" "current_usage $cu"
done
assert_eq "$(ctx_of '{"used_percentage":12,"context_window_size":1000000}')" "▰▱▱▱▱▱▱▱▱▱ 12%" "no current_usage"
