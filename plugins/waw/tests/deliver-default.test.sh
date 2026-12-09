#!/usr/bin/env bash
# tests/deliver-default.test.sh: deliver.sh push of the default branch of a repository listed
# in DELIVER_PUSH_DEFAULT_REPOS (<waw home>/config). Sourced by tests/run.sh into a fresh
# subshell (TEST_ROOT, SETUP_UNDER_TEST, helpers). origin's url names a repository on
# example.com; GIT_SSH is a fake that serves any ssh URL from the case's bare repo under
# TEST_ROOT (FAKE_BARE). glab and gh are fakes that report no protected branches. No network,
# no live files.
set -u

DELIVER=$SETUP_UNDER_TEST/deliver.sh
R=$TEST_ROOT/default
export WAW_HOME=$TEST_ROOT/wawhome
mkdir -p "$R" "$WAW_HOME"
URL=git@example.com:acme/app.git
KEY=example.com/acme/app

for forge_cli in glab gh; do
  cat >"$TEST_ROOT/bin/$forge_cli" <<'EOF'
#!/bin/sh
[ "$1" = api ] && { echo "[]"; exit 0; }
exit 99
EOF
  chmod 755 "$TEST_ROOT/bin/$forge_cli"
done

# git runs: <fake-ssh> [-o ...] [-p port] <host> "git-receive-pack '<path>'"
cat >"$R/fake-ssh" <<'EOF2'
#!/bin/sh
for a; do last=$a; done
exec "${last%% *}" "$FAKE_BARE"
EOF2
chmod 755 "$R/fake-ssh"
export GIT_SSH=$R/fake-ssh
# run.sh allows only file://; ssh here is the fake above, which never leaves TEST_ROOT.
export GIT_ALLOW_PROTOCOL=file:ssh

allow() { printf 'DELIVER_PUSH_DEFAULT_REPOS="%s"\n' "$*" >"$WAW_HOME/config"; }

new_case() { # new_case <name>: bare origin with main, a clone one commit ahead of it
  C=$R/$1
  mkdir -p "$C"
  git init --bare -q "$C/origin.git"
  git init -q -b main "$C/clone"
  git -C "$C/clone" remote add origin "$C/origin.git"
  git -C "$C/clone" commit -q --allow-empty -m init
  git -C "$C/clone" push -q -u origin main
  git -C "$C/clone" remote set-head origin main
  git -C "$C/clone" config remote.origin.url "$URL"
  export FAKE_BARE=$C/origin.git
  git -C "$C/clone" commit -q --allow-empty -m more
  BEFORE=$(osh refs/heads/main)
}

dsh() { # dsh <args...>: run deliver.sh in the clone; sets rc, out, err
  rc=0
  out=$(cd "$C/clone" && "$DELIVER" "$@" 2>"$R/err") || rc=$?
  err=$(cat "$R/err")
}

osh() { git -C "$C/origin.git" rev-parse --verify -q "$1" || true; }
head_of() { git -C "$C/clone" rev-parse HEAD; }

case_listed_default_branch_pushes() {
  new_case listed
  allow "other.example/x/y $KEY"
  dsh push
  assert_eq "$rc" 0 "listed push ($err)"
  assert_contains "$out" "deliver: git push -u origin main (default branch: allowed for $KEY by DELIVER_PUSH_DEFAULT_REPOS)"
  assert_eq "$(osh refs/heads/main)" "$(head_of)" "bare main has the commit"
}

case_unlisted_repository_is_refused() {
  new_case unlisted
  allow "example.com/acme/app-two example.com/acme/ap"
  dsh push
  assert_eq "$rc" 3 "unlisted push"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_no_config_file_is_refused() {
  new_case noconfig
  rm -f "$WAW_HOME/config"
  dsh push
  assert_eq "$rc" 3 "push without a config"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_other_protected_branch_stays_refused() {
  allow "$KEY"
  local b
  for b in release/1 hotfix/1 develop; do
    new_case "other-${b%%/*}"
    git -C "$C/clone" checkout -q -b "$b"
    dsh push
    assert_eq "$rc" 3 "push of $b"
    assert_contains "$err" "is protected"
    assert_eq "$(osh "refs/heads/$b")" "" "$b did not appear"
  done
}

case_lease_push_on_default_stays_refused() {
  new_case lease
  allow "$KEY"
  dsh push --force-with-lease
  assert_eq "$rc" 3 "lease push of main"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_non_fast_forward_is_not_forced() {
  new_case nonff
  allow "$KEY"
  git clone -q --branch main "$C/origin.git" "$C/other"
  git -C "$C/other" commit -q --allow-empty -m theirs
  git -C "$C/other" push -q origin main
  local theirs; theirs=$(osh refs/heads/main)
  [ "$theirs" != "$BEFORE" ] || fail "bare main did not move ahead"
  dsh push
  assert_eq "$rc" 1 "non-fast-forward"
  assert_contains "$err" "push failed"
  assert_eq "$(osh refs/heads/main)" "$theirs" "bare keeps their commit"
}

case_commit_on_default_stays_refused() {
  new_case commit
  allow "$KEY"
  local head; head=$(head_of)
  printf 'message\n' >"$C/msg.txt"
  printf 'a\n' >"$C/clone/a.txt"
  dsh commit --message-file "$C/msg.txt" a.txt
  assert_eq "$rc" 3 "commit on main"
  assert_contains "$err" "is protected"
  assert_eq "$(head_of)" "$head" "no commit"
}

case_mr_from_default_stays_refused() {
  new_case mr
  allow "$KEY"
  printf 'description\n' >"$C/desc.md"
  dsh mr --title T --description-file "$C/desc.md"
  assert_eq "$rc" 3 "mr from main"
  dsh mr --title T --description-file "$C/desc.md" --target develop
  assert_eq "$rc" 3 "mr from main into another branch"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_key_normalisation() {
  new_case keys
  allow "github.com/waw-software/botek"
  local u
  for u in git@github.com:Waw-Software/Botek.git https://github.com/waw-software/botek \
    ssh://git@github.com:22/waw-software/botek.git https://someone@github.com/waw-software/botek.git/; do
    git -C "$C/clone" config remote.origin.url "$u"
    dsh check
    assert_eq "$rc" 0 "$u matches ($err)"
  done
  # A local path has no key, whatever the list says.
  allow "/tmp/x /tmp/x.git tmp/x"
  git -C "$C/clone" config remote.origin.url /tmp/x.git
  dsh check
  assert_eq "$rc" 3 "a local path matches nothing"
  assert_contains "$err" "is protected"
}

case_pushurl_decides() {
  # The list is matched against where the push goes, not against remote.origin.url.
  new_case pushurl
  allow "$KEY"
  git -C "$C/clone" config remote.origin.pushurl git@example.com:acme/other.git
  dsh push
  assert_eq "$rc" 3 "a listed url with an unlisted pushurl"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_push_instead_of_decides() {
  new_case insteadof
  allow "$KEY"
  git -C "$C/clone" config url.git@example.com:acme/other.git.pushInsteadOf "$URL"
  dsh push
  assert_eq "$rc" 3 "a listed url rewritten by pushInsteadOf"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_two_push_urls_are_refused() {
  # git pushes to every push URL: a listed first one cannot cover a second.
  new_case twopush
  allow "$KEY"
  git -C "$C/clone" config --add remote.origin.pushurl "$URL"
  git -C "$C/clone" config --add remote.origin.pushurl git@example.com:acme/other.git
  dsh push
  assert_eq "$rc" 3 "two push URLs"
  assert_contains "$err" "is protected"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "bare unchanged"
}

case_push_refspec_config_is_ignored() {
  # remote.origin.push could map main to another remote ref; the push names both sides.
  new_case pushspec
  allow "$KEY"
  git -C "$C/clone" config remote.origin.push refs/heads/main:refs/heads/elsewhere
  dsh push
  assert_eq "$rc" 0 "listed push with remote.origin.push set ($err)"
  assert_eq "$(osh refs/heads/main)" "$(head_of)" "bare main has the commit"
  assert_eq "$(osh refs/heads/elsewhere)" "" "nothing pushed to the mapped ref"
}

case_list_case_is_ignored() {
  new_case listcase
  allow "Example.COM/Acme/App"
  dsh push
  assert_eq "$rc" 0 "an upper-case list entry ($err)"
  assert_eq "$(osh refs/heads/main)" "$(head_of)" "bare main has the commit"
}

case_check_reports_the_allowance() {
  new_case check
  allow "$KEY"
  dsh check
  assert_eq "$rc" 0 "check ($err)"
  assert_contains "$out" "deliver: main may be pushed (default branch allowed by DELIVER_PUSH_DEFAULT_REPOS)"
  assert_eq "$(osh refs/heads/main)" "$BEFORE" "check pushes nothing"
}

case_listed_default_branch_pushes
case_unlisted_repository_is_refused
case_no_config_file_is_refused
case_other_protected_branch_stays_refused
case_lease_push_on_default_stays_refused
case_non_fast_forward_is_not_forced
case_commit_on_default_stays_refused
case_mr_from_default_stays_refused
case_key_normalisation
case_pushurl_decides
case_push_instead_of_decides
case_two_push_urls_are_refused
case_push_refspec_config_is_ignored
case_list_case_is_ignored
case_check_reports_the_allowance
printf 'deliver-default.test.sh: all cases passed\n'
