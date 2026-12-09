#!/usr/bin/env bash
# tests/sandbox.test.sh — the worker sandbox settings, sandbox-check, the tester guard and the
# fix/steer columns of agent.sh report. Sourced by tests/run.sh (TEST_ROOT, SETUP_UNDER_TEST,
# fail, assert_eq, assert_contains, assert_exit). The fake claude records each worker's argv.
set -u

AGENT=$SETUP_UNDER_TEST/agent.sh
ROOT=$TEST_ROOT/sandbox-cases
ARGS=$TEST_ROOT/claude-args.log
STARTS=$TEST_ROOT/claude-starts.log
mkdir -p "$ROOT"
# The worker starts from an empty environment: the fake claude reads these names from ours.
export AGENT_WORKER_ENV="TEST_ROOT FAKE_CLAUDE_MODE FAKE_CLAUDE_BARRIER"
cp "$TESTS_DIR/fixtures/fake-claude.sh" "$TEST_ROOT/bin/claude"
chmod 755 "$TEST_ROOT/bin/claude"

settings_of() { # settings_of <worker name>: the --settings JSON it was started with
  awk -v n="=== $1" '$0 == n {f=1; next} /^=== /{f=0} f && $1 == "--settings" {getline; print; exit}' "$ARGS"
}
run_worker() { # run_worker <name> <role> <cwd> [args...]: one fake run to the end
  local name=$1 role=$2 cwd=$3; shift 3
  mkdir -p "$cwd"
  printf 'sandbox test brief\n' >"$ROOT/brief.md"
  bash "$AGENT" run --role "$role" --brief "$ROOT/brief.md" --out "$cwd/.ship/t/agents" \
    --cwd "$cwd" --name "$name" --quiet "$@" >"$ROOT/$name.log" 2>"$ROOT/$name.err"
}
jqs() { printf '%s' "$1" | jq -r "$2"; }

case_developer_sandbox() {
  local cwd=$ROOT/dev s
  assert_exit 0 run_worker sb-dev developer "$cwd"
  cwd=$(cd "$cwd" && pwd -P)
  s=$(settings_of sb-dev)
  [ -n "$s" ] || fail "no --settings recorded for sb-dev"
  assert_eq "$(jqs "$s" '.sandbox.enabled')" true "sandbox on"
  assert_eq "$(jqs "$s" '.sandbox.failIfUnavailable')" true "no worker without the sandbox"
  assert_eq "$(jqs "$s" '.sandbox.allowUnsandboxedCommands')" false "no unsandboxed retry"
  assert_eq "$(jqs "$s" '.sandbox.network.strictAllowlist')" true "strict network allowlist"
  assert_eq "$(jqs "$s" '.sandbox.network.allowedDomains | length')" 0 "no network host"
  assert_eq "$(jqs "$s" ".sandbox.network.allowUnixSockets | join(\" \")")" "/private/tmp/claude-$(id -u)/tsx-$(id -u)" "only the tsx IPC socket dir"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.allowWrite | map(select(contains(".local/state/watchman"))) | length')" 0 "the watchman state of the developer is not writable"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.allowWrite[0]')" "$cwd" "writes in the worktree"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.denyRead | index("~/.ssh") != null')" true "ssh keys unreadable"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.denyRead | index("~/.npmrc") != null')" true "npm tokens unreadable"
  assert_eq "$(jqs "$s" '.permissions.deny | index("Read(~/.ssh/**)") != null')" true "Read tool denied on ssh"
  assert_eq "$(jqs "$s" '.sandbox.excludedCommands // "none"')" none "no command outside the sandbox"
  assert_contains "$s" "$SETUP_UNDER_TEST/hooks/worker-guard.sh" "hooks kept"
}

case_tester_and_install() {
  local s
  assert_exit 0 run_worker sb-test tester "$ROOT/test"
  s=$(settings_of sb-test)
  assert_eq "$(jqs "$s" '.sandbox.excludedCommands == null')" true "tester runs nothing outside the sandbox"
  mkdir -p "$ROOT/inst"
  printf 'registry=https://npm.example.invalid/api/\n' >"$ROOT/inst/.npmrc"
  assert_exit 0 run_worker sb-inst developer "$ROOT/inst" --allow-install
  s=$(settings_of sb-inst)
  assert_eq "$(jqs "$s" '.sandbox.network.allowedDomains | index("registry.npmjs.org") != null')" true "npm registry"
  assert_eq "$(jqs "$s" '.sandbox.network.allowedDomains | index("npm.example.invalid") != null')" true "project registry"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.denyRead | index("~/.npmrc") == null')" true "installer reads ~/.npmrc"
  assert_eq "$(jqs "$s" ".sandbox.filesystem.allowWrite | index(\"/private/tmp/pnpm-store-operation-locks-$(id -u)\") != null")" true "installer takes the pnpm 12 store lock"
  s=$(settings_of sb-test)
  assert_eq "$(jqs "$s" '.sandbox.filesystem.allowWrite | map(select(startswith("/private/tmp/"))) | length')" 0 "no /tmp write without --allow-install"
}

case_sandbox_off_and_check() {
  local s
  AGENT_SANDBOX=off assert_exit 0 run_worker sb-off developer "$ROOT/off"
  s=$(settings_of sb-off)
  assert_eq "$(jqs "$s" 'has("sandbox")')" false "AGENT_SANDBOX=off leaves the sandbox out"
  assert_eq "$(jqs "$s" '.permissions.deny | length > 0')" true "Read denies stay"
  AGENT_SANDBOX=off assert_exit 3 bash "$AGENT" sandbox-check
  if [ "$(uname -s)" = Darwin ]; then
    assert_exit 0 bash "$AGENT" sandbox-check
  fi
}

case_tester_waits_for_developer() {
  local cwd=$ROOT/busy pid n=0
  mkdir -p "$cwd"
  printf 'hold\n' >"$ROOT/brief.md"
  FAKE_CLAUDE_MODE=barrier FAKE_CLAUDE_BARRIER="$ROOT/go" bash "$AGENT" run --role developer \
    --brief "$ROOT/brief.md" --out "$cwd/.ship/t/agents" --cwd "$cwd" --name sb-busy --quiet \
    >"$ROOT/sb-busy.log" 2>&1 &
  pid=$!
  while ! grep -q '^sb-busy' "$STARTS" 2>/dev/null; do
    n=$((n + 1)); [ "$n" -le 250 ] || fail "sb-busy never started"; sleep 0.1
  done
  assert_exit 2 run_worker sb-early tester "$cwd"
  assert_contains "$(cat "$ROOT/sb-early.err")" "developer sb-busy is still working" "the reason names it"
  assert_exit 0 run_worker sb-elsewhere tester "$ROOT/other"
  touch "$ROOT/go"
  assert_exit 0 wait "$pid"
  assert_exit 0 run_worker sb-late tester "$cwd"
}

case_report_fix_and_steer() {
  local d=$ROOT/report out
  mkdir -p "$d"
  {
    printf 'started\tname\tsession\trole\tmodel\tstatus\tturns\tseconds\tin\tout\n'
    printf 't\tdev-a\ts1\tdeveloper\tm-dev\tok\t10\t60\t100\t10\n'
    printf 't\tdev-a-fix1\ts1\tdeveloper\tm-dev\tok\t5\t60\t100\t10\n'
    printf 't\tdev-a-fix2\ts1\tdeveloper\tm-dev\tok\t5\t60\t100\t10\n'
    printf 't\tdev-b\ts2\tdeveloper\tm-dev\tok\t10\t60\t100\t10\n'
    printf 't\tinv-1\ts3\tinvestigator\tm-inv\tok\t10\t60\t100\t10\n'
  } >"$d/runs.tsv"
  : >"$d/dev-b.steer-1.md"
  : >"$d/dev-b.steer-2.md"
  out=$(bash "$AGENT" report "$d")
  assert_contains "$out" "fix steer" "new columns"
  assert_contains "$(printf '%s\n' "$out" | grep '^developer')" "    4      0    2     2" "developer: 4 runs, 2 fix, 2 steer"
  assert_contains "$out" "developer slices: 2, fix runs per slice: 1.0" "per slice"
}

case_budget_in_real_dollars() {
  local budget
  printf '# test prices\ntest-developer-model\t0.2\t0.5\t0.05\t\n' >"$TEST_ROOT/prices.tsv"
  AGENT_PRICES=$TEST_ROOT/prices.tsv assert_exit 0 run_worker sb-budget developer "$ROOT/budget"
  budget=$(awk '/^=== sb-budget$/{f=1; next} /^=== /{f=0} f && $1 == "--max-budget-usd" {getline; print; exit}' "$ARGS")
  # 5 real dollars at 0.2/0.5/0.05 for the typical mix = 5 * 1.66 / 0.074
  assert_eq "$budget" "112.16" "budget converted to Claude Code's Opus-rate dollars"
  assert_exit 0 run_worker sb-noprice developer "$ROOT/noprice"
  budget=$(awk '/^=== sb-noprice$/{f=1; next} /^=== /{f=0} f && $1 == "--max-budget-usd" {getline; print; exit}' "$ARGS")
  assert_eq "$budget" "5" "no price: the budget as it is"
  # a native Claude model has a price in the plugin's defaults, for the ledger only
  { grep -v '^AGENT_DEVELOPER_MODEL=' "$WAW_CONFIG"
    printf 'AGENT_DEVELOPER_MODEL="claude-haiku-5-5"\n'; } >"$ROOT/config-haiku"
  WAW_CONFIG=$ROOT/config-haiku assert_exit 0 run_worker sb-native developer "$ROOT/native" --budget 5
  budget=$(awk '/^=== sb-native$/{f=1; next} /^=== /{f=0} f && $1 == "--max-budget-usd" {getline; print; exit}' "$ARGS")
  assert_eq "$budget" "5" "a Claude model: the budget as it is"
}

case_space_path_denied() {
  local s d="$HOME/.claude/waw/workers/spaced route"
  mkdir -p "$d"
  printf '{}\n' >"$d/settings.json"
  assert_exit 0 run_worker sb-space developer "$ROOT/space"
  s=$(settings_of sb-space)
  assert_eq "$(jqs "$s" '.permissions.deny | index("Read(~/.claude/waw/workers/spaced route/settings.json)") != null')" true "space path in Read deny"
  assert_eq "$(jqs "$s" '.sandbox.filesystem.denyRead | index("~/.claude/waw/workers/spaced route/settings.json") != null')" true "space path in denyRead"
  rm -rf "$d"
}

case_new_default_denies() {
  local s p
  assert_exit 0 run_worker sb-newdeny developer "$ROOT/newdeny"
  s=$(settings_of sb-newdeny)
  for p in "~/.gnupg" "~/.kube" "~/.config/gcloud" "~/.azure" "~/.config/azure" "~/.config/doctl" "~/.oci" \
    "~/.zsh_history" "~/.bash_history" "~/.sh_history" "~/.zhistory" "~/.zsh_sessions" "~/.bash_sessions" \
    "~/.local/share/fish/fish_history" "~/Library/Application Support/Google/Chrome" \
    "~/Library/Application Support/Chromium" "~/Library/Application Support/Firefox" \
    "~/Library/Application Support/BraveSoftware" "~/Library/Application Support/1Password" \
    "~/Library/Application Support/Code/User/globalStorage"; do
    printf '%s' "$s" | jq -e --arg p "$p" '(.sandbox.filesystem.denyRead | index($p)) != null
      and (.permissions.deny | index("Read(\($p))")) != null and (.permissions.deny | index("Read(\($p)/**)")) != null' >/dev/null ||
      fail "default deny missing: $p"
  done
}

case_read_deny_file() {
  local s cwd=$ROOT/rd err
  mkdir -p "$cwd" "$HOME/.claude/waw"
  cwd=$(cd "$cwd" && pwd -P)
  {
    printf '# neighbours\n\n'
    printf '%s\n' "$TEST_ROOT/sibling checkout" "~/other-repo" "$cwd" "$ROOT"
  } >"$HOME/.claude/waw/read-deny"
  assert_exit 0 run_worker sb-rd developer "$cwd"
  s=$(settings_of sb-rd)
  printf '%s' "$s" | jq -e --arg p "$TEST_ROOT/sibling checkout" '(.sandbox.filesystem.denyRead | index($p)) != null
    and (.permissions.deny | index("Read(/\($p)/**)")) != null and (.permissions.deny | index("Read(/\($p))")) != null' >/dev/null || fail "read-deny line with a space missing (absolute: //path in permissions.deny)"
  printf '%s' "$s" | jq -e '.sandbox.filesystem.denyRead | index("~/other-repo") != null' >/dev/null || fail "~/ read-deny line missing"
  printf '%s' "$s" | jq -e '(.permissions.deny | index("Read(~/other-repo/**)")) != null' >/dev/null || fail "~/ entry must stay Read(~/...)"
  printf '%s' "$s" | jq -e --arg c "$cwd" '.sandbox.filesystem.denyRead | index($c) == null' >/dev/null || fail "the worktree itself was denied"
  printf '%s' "$s" | jq -e --arg c "$ROOT" '.sandbox.filesystem.denyRead | index($c) == null' >/dev/null || fail "a parent of the worktree was denied"
  err=$(cat "$ROOT/sb-rd.err")
  assert_contains "$err" "agent.sh: read-deny: $cwd contains the worktree, skipped" "warning for the scope"
  assert_contains "$err" "agent.sh: read-deny: $ROOT contains the worktree, skipped" "warning for a parent"
  rm -f "$HOME/.claude/waw/read-deny"
}

case_parent_env_allowlist() {
  local f=$TEST_ROOT/claude-env-sb-env.log
  WAW_TEST_SECRET=leak AWS_SESSION_TOKEN=leak WAW_TEST_PASS=passed AGENT_WORKER_ENV="$AGENT_WORKER_ENV WAW_TEST_PASS" \
    assert_exit 0 run_worker sb-env developer "$ROOT/env"
  [ -s "$f" ] || fail "the fake claude recorded no environment"
  ! grep -q '^WAW_TEST_SECRET=' "$f" || fail "WAW_TEST_SECRET leaked to the worker"
  ! grep -q '^AWS_SESSION_TOKEN=' "$f" || fail "AWS_SESSION_TOKEN leaked to the worker"
  grep -q "^HOME=$HOME\$" "$f" || fail "HOME missing"
  grep -q '^PATH=' "$f" || fail "PATH missing"
  grep -q '^AGENT_ROLE=developer$' "$f" || fail "AGENT_ROLE missing"
  grep -q '^AGENT_NAME=sb-env$' "$f" || fail "AGENT_NAME missing"
  grep -q '^WAW_TEST_PASS=passed$' "$f" || fail "a name in AGENT_WORKER_ENV did not pass"
}

case_proxy_credentials() {
  local f=$TEST_ROOT/claude-env-sb-proxy.log
  HTTPS_PROXY=http://u:p@proxy:3128 HTTP_PROXY=http://proxy:3128 assert_exit 0 run_worker sb-proxy developer "$ROOT/proxy"
  ! grep -q '^HTTPS_PROXY=' "$f" || fail "a proxy value with credentials was passed by default"
  grep -q '^HTTP_PROXY=http://proxy:3128$' "$f" || fail "a proxy value without credentials was not passed"
  HTTPS_PROXY=u:p@proxy:3128 NO_PROXY=localhost,.example.test HTTP_PROXY=http://proxy:3128/path@x \
    assert_exit 0 run_worker sb-proxy3 developer "$ROOT/proxy3"
  f=$TEST_ROOT/claude-env-sb-proxy3.log
  ! grep -q '^HTTPS_PROXY=' "$f" || fail "a schemeless proxy value with credentials was passed by default"
  grep -q '^NO_PROXY=localhost,.example.test$' "$f" || fail "NO_PROXY without @ was not passed"
  grep -q '^HTTP_PROXY=http://proxy:3128/path@x$' "$f" || fail "an @ after the host was taken for credentials"
  f=$TEST_ROOT/claude-env-sb-proxy2.log
  HTTPS_PROXY=http://u:p@proxy:3128 AGENT_WORKER_ENV="$AGENT_WORKER_ENV HTTPS_PROXY" assert_exit 0 run_worker sb-proxy2 developer "$ROOT/proxy2"
  grep -q '^HTTPS_PROXY=http://u:p@proxy:3128$' "$f" || fail "a proxy named in AGENT_WORKER_ENV was not passed"
}

case_worker_git_and_state_env() {
  local f=$TEST_ROOT/claude-env-sb-gitenv.log cfg=$SETUP_UNDER_TEST/lib/worker.gitconfig repo=$ROOT/signrepo state rel home
  # the state dir is gone after the run: while it runs, record the claude link and write
  # through it, as Claude Code does with its version locks
  cat >"$TEST_ROOT/bin/claude" <<EOF
#!/bin/sh
readlink "\$XDG_STATE_HOME/claude" >"$TEST_ROOT/claude-state-link.log"
[ ! -d "\$XDG_STATE_HOME/watchman" ] || : >"$TEST_ROOT/claude-state-watchman.log"
! kill -0 "\$(cat "\$XDG_STATE_HOME/.owner")" || : >"$TEST_ROOT/claude-state-owner.log"
: >"\$XDG_STATE_HOME/claude/test.lock"
exec bash "$TESTS_DIR/fixtures/fake-claude.sh" "\$@"
EOF
  XDG_STATE_HOME=$TEST_ROOT/elsewhere GIT_CONFIG_GLOBAL=$TEST_ROOT/elsewhere.gitconfig WATCHMAN_NO_SPAWN=0 \
    AGENT_WORKER_ENV="$AGENT_WORKER_ENV GIT_CONFIG_GLOBAL XDG_STATE_HOME WATCHMAN_NO_SPAWN" \
    assert_exit 0 run_worker sb-gitenv developer "$ROOT/gitenv"
  cp "$TESTS_DIR/fixtures/fake-claude.sh" "$TEST_ROOT/bin/claude"
  assert_eq "$(cat "$TEST_ROOT/claude-state-link.log")" "$TEST_ROOT/elsewhere/claude" "claude in the state dir links to the commander's Claude state"
  [ -f "$TEST_ROOT/elsewhere/claude/test.lock" ] || fail "removing the state dir removed what is behind the claude link"
  [ -s "$f" ] || fail "the fake claude recorded no environment"
  state=$(sed -n 's/^XDG_STATE_HOME=//p' "$f")
  grep -qxF "GIT_CONFIG_GLOBAL=$cfg" "$f" || fail "the worker's global git config is not the plugin's"
  [[ $state =~ ^"$HOME"/\.local/state/waw/s\.[A-Za-z0-9]{6}$ ]] || fail "the worker has no short XDG_STATE_HOME of its own: [$state]"
  [ -f "$TEST_ROOT/claude-state-watchman.log" ] || fail "the state dir had no watchman/ during the run"
  [ -f "$TEST_ROOT/claude-state-owner.log" ] || fail "the state dir named no live owner during the run"
  assert_eq "$(jqs "$(settings_of sb-gitenv)" "[.sandbox.filesystem.allowWrite[]
      | select(startswith(\"$HOME/.local\") or startswith(\"~/.local\"))] | join(\" \")")" \
    "$state/watchman" "under ~/.local only the run's own watchman dir is writable"
  # watchman's socket, <state>/watchman/<user>-state/sock (22 bytes more than the user, with the
  # NUL), under a real home: the test's HOME sits deep in TMPDIR
  rel=${state#"$HOME"} home=/Users/$USER
  [ $((${#home} + ${#rel} + ${#USER} + 22)) -lt 104 ] || fail "watchman's socket path would be too long: $home$rel"
  grep -qxF "WATCHMAN_NO_SPAWN=1" "$f" || fail "WATCHMAN_NO_SPAWN missing"
  ! grep -qF "$TEST_ROOT/elsewhere" "$f" || fail "a commander's path reached the worker"
  ! grep -qxF "WATCHMAN_NO_SPAWN=0" "$f" || fail "the commander's WATCHMAN_NO_SPAWN reached the worker"
  [ ! -e "$state" ] || fail "the worker's state dir was left behind"
  [ ! -e "$HOME/.cache/waw/xdg-state" ] || fail "a state dir shared by all workers was created"
  assert_eq "$(git config --file "$cfg" --list | cut -d= -f1 | sort | tr '\n' ' ')" \
    "commit.gpgsign tag.gpgsign user.email user.name " "keys of the worker's git config"
  printf '[commit]\n\tgpgsign = true\n[gpg]\n\tprogram = false\n' >"$ROOT/signing.gitconfig"
  git init -q "$repo" || fail "git init failed"
  ! GIT_CONFIG_GLOBAL=$ROOT/signing.gitconfig git -C "$repo" commit -q --allow-empty -m x 2>/dev/null ||
    fail "a commit that has to sign succeeded"
  GIT_CONFIG_GLOBAL=$cfg assert_exit 0 git -C "$repo" commit -q --allow-empty -m x
}

case_state_sweep() {
  local root=$HOME/.local/state/waw kept=$ROOT/swept-target
  mkdir -p "$root/s.old000" "$root/s.new000" "$kept"
  : >"$kept/file"
  ln -s "$kept" "$root/s.old000/claude"
  touch -t "$(date -v-2d +%Y%m%d%H%M 2>/dev/null || date -d '2 days ago' +%Y%m%d%H%M)" "$root/s.old000"
  assert_exit 0 run_worker sb-sweep developer "$ROOT/sweep"
  [ ! -e "$root/s.old000" ] || fail "a state dir two days old was not swept"
  [ -d "$root/s.new000" ] || fail "a fresh state dir was swept"
  [ -f "$kept/file" ] || fail "the sweep followed the claude link"

  local old live dead
  old=$(date -v-2d +%Y%m%d%H%M 2>/dev/null || date -d '2 days ago' +%Y%m%d%H%M)
  sleep 30 &
  live=$!
  sh -c 'exit 0' &
  dead=$!
  wait "$dead"
  mkdir -p "$root/s.live00" "$root/s.dead00"
  printf '%s\n' "$live" >"$root/s.live00/.owner"
  printf '%s\n' "$dead" >"$root/s.dead00/.owner"
  : >"$root/r.old000"
  : >"$root/r.new000"
  touch -t "$old" "$root/s.live00" "$root/s.dead00" "$root/r.old000"
  assert_exit 0 run_worker sb-sweep2 developer "$ROOT/sweep2"
  kill "$live"
  wait "$live" 2>/dev/null || true
  [ -d "$root/s.live00" ] || fail "an old state dir whose owner is alive was swept"
  [ ! -e "$root/s.dead00" ] || fail "an old state dir whose owner is gone was not swept"
  [ ! -e "$root/r.old000" ] || fail "a staged report two days old was not swept"
  [ -f "$root/r.new000" ] || fail "a fresh staged report was swept"
  rm -rf "$root/s.live00" "$root/r.new000"
}

case_result_not_written_through_symlink() {
  local cwd=$ROOT/link victim=$TEST_ROOT/victim vdir=$TEST_ROOT/victim-dir out
  out=$cwd/.ship/t/agents
  mkdir -p "$out" "$vdir"
  printf 'keep me\n' >"$victim"
  ln -s "$victim" "$out/sb-link.result.json"
  assert_exit 0 run_worker sb-link developer "$cwd"
  assert_eq "$(cat "$victim")" "keep me" "the target of a planted result link"
  [ -f "$out/sb-link.result.json" ] && [ ! -L "$out/sb-link.result.json" ] || fail "the result is not a regular file"
  jq -e 'type == "object" and (has("error") | not)' "$out/sb-link.result.json" >/dev/null || fail "the result is not the report"
  [ -z "$(find "$out" -name '*.result.json.tmp')" ] || fail "a result.json.tmp was left"
  ln -s "$vdir" "$out/sb-linkdir.result.json"
  assert_exit 0 run_worker sb-linkdir developer "$cwd"
  [ -z "$(ls -A "$vdir")" ] || fail "the report was moved into the directory behind a planted link"
  [ -f "$out/sb-linkdir.result.json" ] && [ ! -L "$out/sb-linkdir.result.json" ] || fail "the result is not a regular file"
}

overlap_run() { # overlap_run <name> <cwd> <out>: a launch whose stderr goes to sb-overlap.err
  bash "$AGENT" run --role developer --brief "$ROOT/brief.md" --cwd "$2" --out "$3" \
    --name "$1" --quiet 2>"$ROOT/sb-overlap.err"
}

case_state_root_overlap_refused() {
  local state=$HOME/.local/state n=0 flag path
  mkdir -p "$state/waw/s.other0" "$ROOT/overlap"
  ln -s "$state/waw" "$ROOT/overlap/alias"
  printf 'sandbox test brief\n' >"$ROOT/brief.md"
  # --cwd/--out that contain the state root, are it, or are inside it
  for path in "cwd $HOME" "out $HOME/.local" "out $state" "out $state/waw" "out $state/waw/s.other0" \
    "cwd $state/waw" "out $ROOT/overlap/alias"; do
    flag=${path%% *} path=${path#* } n=$((n + 1))
    if [ "$flag" = cwd ]; then
      assert_exit 2 overlap_run "sb-overlap$n" "$path" "$ROOT/overlap/out"
    else
      assert_exit 2 overlap_run "sb-overlap$n" "$ROOT/overlap" "$path"
    fi
    assert_contains "$(cat "$ROOT/sb-overlap.err")" "--$flag " "$flag $path: the flag is named"
    assert_contains "$(cat "$ROOT/sb-overlap.err")" "state root ~/.local/state: refused" "$flag $path: the reason"
  done
  rm -rf "$state/waw/s.other0"
}

case_npmrc_userconfig() {
  local f=$TEST_ROOT/claude-env-sb-npmrc.log
  # the state dir is gone after the run: look at the file while it runs
  cat >"$TEST_ROOT/bin/claude" <<EOF
#!/bin/sh
[ -f "\$NPM_CONFIG_USERCONFIG" ] && [ ! -s "\$NPM_CONFIG_USERCONFIG" ] && echo ok >"$TEST_ROOT/npmrc-check.log"
exec bash "$TESTS_DIR/fixtures/fake-claude.sh" "\$@"
EOF
  NPM_CONFIG_USERCONFIG=$TEST_ROOT/elsewhere.npmrc AGENT_WORKER_ENV="$AGENT_WORKER_ENV NPM_CONFIG_USERCONFIG" \
    assert_exit 0 run_worker sb-npmrc developer "$ROOT/npmrc"
  cp "$TESTS_DIR/fixtures/fake-claude.sh" "$TEST_ROOT/bin/claude"
  grep -qE "^NPM_CONFIG_USERCONFIG=$HOME/\.local/state/waw/s\.[A-Za-z0-9]{6}/npmrc\$" "$f" ||
    fail "the worker's npm user config is not the run's own file"
  assert_eq "$(cat "$TEST_ROOT/npmrc-check.log" 2>/dev/null)" ok "an empty file during the run"
  ! grep -qF "$TEST_ROOT/elsewhere.npmrc" "$f" || fail "the commander's NPM_CONFIG_USERCONFIG reached the worker"
  assert_eq "$(jqs "$(settings_of sb-npmrc)" '.sandbox.filesystem.denyRead | index("~/.npmrc") != null')" true "~/.npmrc stays denied"
  assert_exit 0 run_worker sb-npmrc-inst developer "$ROOT/npmrc-inst" --allow-install
  f=$TEST_ROOT/claude-env-sb-npmrc-inst.log
  [ -s "$f" ] || fail "the fake claude recorded no environment"
  ! grep -q '^NPM_CONFIG_USERCONFIG=' "$f" || fail "an install worker got NPM_CONFIG_USERCONFIG"
}

case_accept_edits_tools() {
  local cwd=$ROOT/acc block
  mkdir -p "$cwd/.claude"
  printf '{"permissions":{"disableBypassPermissionsMode":"disable"}}\n' >"$cwd/.claude/settings.json"
  assert_exit 0 run_worker sb-acc developer "$cwd"
  block=$(awk '$0 == "=== sb-acc" {f=1; next} /^=== /{f=0} f' "$ARGS")
  assert_eq "$(printf '%s\n' "$block" | awk '$0 == "--permission-mode" {getline; print; exit}')" acceptEdits "acceptEdits mode"
  printf '%s\n' "$block" | grep -qxF 'Bash(rg:*)' || fail "rg is not allowed"
  ! printf '%s\n' "$block" | grep -qxE 'Grep|Glob' || fail "Grep or Glob is given to an acceptEdits worker"
}

case_task_dir_split_layout() {
  local p s
  mkdir -p "$ROOT/wt2" "$ROOT/main/.ship/t2"
  printf 'sandbox test brief\n' >"$ROOT/brief.md"
  assert_exit 0 bash "$AGENT" run --role tester --brief "$ROOT/brief.md" --cwd "$ROOT/wt2" \
    --out "$ROOT/main/.ship/t2/agents" --name sb-split --quiet
  p=$(cd "$ROOT/main/.ship/t2" && pwd -P)
  s=$(settings_of sb-split)
  assert_eq "$(printf '%s' "$s" | jq --arg p "$p" '.sandbox.filesystem.allowWrite | index($p) != null')" true "the task dir is writable"
  grep -qxF "AGENT_TASK_DIR=$p" "$TEST_ROOT/claude-env-sb-split.log" || fail "AGENT_TASK_DIR is not the task dir"
}

case_task_dir_plain_out() {
  local p s
  mkdir -p "$ROOT/wt3" "$ROOT/plainout"
  printf 'sandbox test brief\n' >"$ROOT/brief.md"
  assert_exit 0 bash "$AGENT" run --role tester --brief "$ROOT/brief.md" --cwd "$ROOT/wt3" \
    --out "$ROOT/plainout" --name sb-plain --quiet
  p=$(cd "$ROOT/plainout" && pwd -P)
  s=$(settings_of sb-plain)
  grep -qxF "AGENT_TASK_DIR=$p" "$TEST_ROOT/claude-env-sb-plain.log" || fail "AGENT_TASK_DIR is not the run dir"
  assert_eq "$(printf '%s' "$s" | jq --arg p "$p" '[.sandbox.filesystem.allowWrite[] | select(. == $p)] | length')" 1 "the run dir once"
}

case_prompt_paths() {
  local cwd=$ROOT/paths prompt
  assert_exit 0 run_worker sb-paths tester "$cwd"
  cwd=$(cd "$cwd" && pwd -P)
  prompt=$(cat "$cwd/.ship/t/agents/sb-paths.system.md")
  ! printf '%s\n' "$prompt" | grep -qE '@[A-Z_]+@' || fail "a placeholder is left in the prompt"
  assert_contains "$prompt" "$cwd/.ship/t/agents" "the run dir"
  assert_contains "$prompt" "$cwd/.ship/t/scratch/sb-paths/" "the scratch dir"
  assert_contains "$prompt" "$SETUP_UNDER_TEST/ask.sh" "ask.sh"
}

case_verifier_sandbox() {
  local cwd=$ROOT/ver s out
  mkdir -p "$cwd/.claude"
  cwd=$(cd "$cwd" && pwd -P)
  printf '{"permissions":{"deny":["Read(.env)"],"disableBypassPermissionsMode":"disable"}}\n' >"$cwd/.claude/settings.json"
  assert_exit 0 run_worker sb-ver verifier "$cwd"
  s=$(settings_of sb-ver)
  printf '%s' "$s" | jq -e --arg c "$cwd" '.sandbox.filesystem
    | (.allowWrite | index($c) == null and index($c + "/.ship/t/agents") != null and index($c + "/.ship/t") != null)
      and (has("denyWrite") | not)' >/dev/null ||
    fail "verifier writes: $(jqs "$s" '.sandbox.filesystem | {allowWrite, denyWrite}')"
  grep -qxF "PWD=$cwd/.ship/t" "$TEST_ROOT/claude-env-sb-ver.log" || fail "the verifier does not start in its task dir"
  grep -qxF "AGENT_SCOPE=$cwd" "$TEST_ROOT/claude-env-sb-ver.log" || fail "the verifier's scope is not the worktree"
  # the project's settings do not load from the task dir: its Read denies are in --settings
  printf '%s' "$s" | jq -e --arg p "$cwd/**/.env" '(.sandbox.filesystem.denyRead | index($p)) != null
    and (.permissions.deny | index("Read(/\($p))")) != null' >/dev/null || fail "the project's Read(.env) deny is lost"
  awk '$0 == "=== sb-ver" {f=1; next} /^=== /{f=0} f' "$ARGS" | grep -qxF "Bash(git -C $cwd diff:*)" ||
    fail "git -C <worktree> diff is not allowed"
  # the run dir outside the worktree
  mkdir -p "$ROOT/vermain/.ship/t/agents"
  out=$(cd "$ROOT/vermain/.ship/t/agents" && pwd -P)
  assert_exit 0 bash "$AGENT" run --role verifier --brief "$ROOT/brief.md" --cwd "$cwd" --out "$out" --name sb-ver2 --quiet
  s=$(settings_of sb-ver2)
  printf '%s' "$s" | jq -e --arg c "$cwd" --arg o "$out" '.sandbox.filesystem
    | (.allowWrite | index($c) == null and index($o) != null) and (has("denyWrite") | not)' >/dev/null ||
    fail "verifier, run dir outside: $(jqs "$s" '.sandbox.filesystem | {allowWrite, denyWrite}')"
  grep -qxF "PWD=${out%/agents}" "$TEST_ROOT/claude-env-sb-ver2.log" || fail "the verifier does not start in the outer task dir"
  assert_exit 0 run_worker sb-ver-dev developer "$cwd"
  s=$(settings_of sb-ver-dev)
  assert_eq "$(jqs "$s" '.sandbox.filesystem.allowWrite[0]')" "$cwd" "a developer writes its worktree"
  grep -qxF "PWD=$cwd" "$TEST_ROOT/claude-env-sb-ver-dev.log" || fail "a developer does not start in the worktree"
}

case_brief_link_refused() {
  local d=$ROOT/brieflink b
  mkdir -p "$d/real/sub" "$d/wt"
  d=$(cd "$d" && pwd -P)
  printf 'sandbox test brief\n' >"$d/real/sub/brief.md"
  ln -s "$d/real/sub/brief.md" "$d/link.md"
  ln -s "$d/real" "$d/alias"
  for b in "$d/link.md" "$d/alias/sub/brief.md"; do
    assert_exit 2 bash "$AGENT" run --role developer --brief "$b" --cwd "$d/wt" --out "$d/out" \
      --name sb-brief --quiet 2>"$d/err"
    assert_contains "$(cat "$d/err")" "--brief must be a regular file, not a link: $b" "the link is named"
  done
  printf 'two  spaces \n\n\tno final newline' >"$d/real/plain.md"
  assert_exit 0 bash "$AGENT" run --role developer --brief "$d/real/plain.md" --cwd "$d/wt" --out "$d/out" \
    --name sb-brief-ok --quiet
  cmp -s "$d/real/plain.md" "$d/out/sb-brief-ok.brief.md" || fail "the brief was not copied as it is"
}

case_prompt_limits() {
  local cwd prompt p env_log=$TEST_ROOT/claude-env-sb-lim.log budget
  assert_exit 0 run_worker sb-lim developer "$ROOT/lim" --timeout 45 --budget 3
  cwd=$(cd "$ROOT/lim" && pwd -P)
  p=$cwd/.ship/t/agents/sb-lim.system.md
  prompt=$(cat "$p")
  budget=$(awk '/^=== sb-lim$/{f=1; next} /^=== /{f=0} f && $1 == "--max-budget-usd" {getline; print; exit}' "$ARGS")
  assert_contains "$prompt" "## Your limits" "the block"
  assert_contains "$prompt" "ends after 45 minutes" "the time limit"
  assert_contains "$prompt" "Budget: $budget US dollars" "the budget"
  assert_contains "$prompt" "hand-off notes" "the advice"
  assert_contains "$prompt" "Elapsed:" "the elapsed line"
  [ -n "$(tail -n 1 "$p")" ] || fail "the prompt ends with an empty line"
  [ "$(grep -n '## Your limits' "$p" | head -n 1 | cut -d: -f1)" -gt "$(grep -n '# Role: developer' "$p" | head -n 1 | cut -d: -f1)" ] ||
    fail "the limits block is not after the role text"
  assert_eq "$(jqs "$(settings_of sb-lim)" '.hooks.PostToolUse[0].hooks[0].command' | sed 's#.*/hooks/#/hooks/#')" "/hooks/elapsed.sh" "the elapsed hook"
  grep -qxF 'AGENT_TIMEOUT_MIN=45' "$env_log" || fail "AGENT_TIMEOUT_MIN is not 45"
  grep -qE '^AGENT_STARTED=[0-9]+$' "$env_log" || fail "AGENT_STARTED is not in the worker env"
  ! grep -q '^AGENT_ELAPSED_EVERY=' "$env_log" || fail "AGENT_ELAPSED_EVERY set without the commander's"
  AGENT_ELAPSED_EVERY=0 assert_exit 0 run_worker sb-lim0 developer "$ROOT/lim0"
  grep -qxF 'AGENT_ELAPSED_EVERY=0' "$TEST_ROOT/claude-env-sb-lim0.log" || fail "AGENT_ELAPSED_EVERY=0 not forwarded"
  AGENT_ELAPSED_EVERY=abc assert_exit 0 run_worker sb-limx developer "$ROOT/limx"
  ! grep -q '^AGENT_ELAPSED_EVERY=' "$TEST_ROOT/claude-env-sb-limx.log" || fail "a non-numeric AGENT_ELAPSED_EVERY was forwarded"
}

case_developer_sandbox
case_prompt_limits
case_verifier_sandbox
case_brief_link_refused
case_worker_git_and_state_env
case_npmrc_userconfig
case_accept_edits_tools
case_task_dir_split_layout
case_task_dir_plain_out
case_prompt_paths
case_state_sweep
case_result_not_written_through_symlink
case_state_root_overlap_refused
case_budget_in_real_dollars
case_tester_and_install
case_sandbox_off_and_check
case_tester_waits_for_developer
case_report_fix_and_steer
case_space_path_denied
case_new_default_denies
case_read_deny_file
case_parent_env_allowlist
case_proxy_credentials
printf 'sandbox.test.sh: all twenty-three cases passed\n'
