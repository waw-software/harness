# shellcheck shell=bash
# lib/ledger.sh — the one ledger contract: where it is, what a record is, how one is
# appended, and the model prices its costs come from. Sourced; bash 3.2; safe under set -u;
# defines functions only.
#
# Path: ledger_file = <ledger_dir>/ledger.jsonl; ledger_dir = $AGENT_STATE_DIR, else
# <waw_home>/state. It lives in the waw home, so it survives deleted workspaces.
# Readers read ledger.jsonl plus ledger.d/* (the records written without the lock).
#
# Record: one JSON object per line. Common fields:
#   {v:1, kind, t, project, task (slug|null)}       t: ledger_now
# Kinds and their further fields:
#   run-start          run_id, name, role, model, route, runner, session, resumed,
#                      commander_session, cwd, run_dir
#   run                the run-start fields, and status, end, seconds, turns,
#                      tokens{uncached_in, cache_read, cache_write, cache_write_5m,
#                      cache_write_1h, out}, cost_usd, cost_basis (tokens|sub|none),
#                      cost_incomplete, cost_cc, steers, segments, results
#   event              run_id, name, type, text (at most 400 characters)
#   stage, wait, resume  session, stage, reason, cost_usd_cum,
#                      cost_basis (transcript|none)
#
# Lock: mkdir <ledger_dir>/ledger.lock.d. mkdir is atomic on POSIX, works with bash 3.2 and
# gives one code path everywhere; lockf and shlock are macOS-only, and flock is absent there.
# The lock holds a file, owner: the writer's pid, hard-linked into place, so it is never
# partial and never replaces another's (link(2) fails if the name exists). A writer appends,
# and later releases, only while owner is its own pid; one that lost its lock spills.
# A lock is stale when that pid is dead, or when it stays without an owner, the same inode,
# across LEDGER_OWNERLESS_WAIT (default 1 s). No wall clock: a clock step made live locks
# look old, and two writers tore a line. The holder releases by renaming the lock away. A
# stale lock is removed only under a second mkdir lock, ledger.lock.d.reap. A waiter that
# removed it directly, or renamed it away first, would not be safe: between its check and
# its rmdir or mv another writer may have removed the stale lock and taken a fresh one under
# the same name. The reap lock is never removed as stale (that would be the same race): if a
# writer dies holding it while a dead writer's lock is there, records go to ledger.d/ until
# both dirs are removed by hand; none is lost.
# Known limit: a dead owner whose pid a live process reuses keeps its lock, so records spill
# (none lost) until that process ends; no start-time check, as on Linux it follows the wall clock.
# A writer that does not get the lock in LEDGER_LOCK_TRIES tries (default 100, 0.05 s apart;
# tests lower it) writes its record to a file of its own under ledger.d/.

_LEDGER_LIB_DIR=$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

waw_home() {
  local h=${WAW_HOME:-${CLAUDE_CONFIG_DIR:-${CLAUDE_HOME:-$HOME/.claude}}/waw}
  printf '%s\n' "$h" | tr -s /
}

ledger_dir() { printf '%s\n' "${AGENT_STATE_DIR:-$(waw_home)/state}"; }

ledger_file() { printf '%s/ledger.jsonl\n' "$(ledger_dir)"; }

ledger_now() { date +%Y-%m-%dT%H:%M:%S%z; }

# ledger_project <dir>: the name of the repository's main checkout (the same from each of its
# worktrees), else the name of the directory.
ledger_project() {
  local common
  if common=$(git -c core.fsmonitor=false -C "$1" rev-parse --path-format=absolute \
    --git-common-dir 2>/dev/null) && [ -n "$common" ]; then
    basename "$(dirname "$common")"
  else
    basename "$1"
  fi
}

prices_file() { printf '%s\n' "${AGENT_PRICES:-$(waw_home)/prices.tsv}"; }

# price_any <model>: "input output cache-read cache-write cache-write-1h", US dollars per 1M
# tokens, from prices_file, else from the plugin's defaults; nothing for an unknown model.
# An empty cache read or cache write is the input price, an empty 1h write twice the input.
price_any() {
  local f p
  for f in "$(prices_file)" "$_LEDGER_LIB_DIR/../../defaults/prices.tsv"; do
    [ -f "$f" ] || continue
    p=$(awk -F'\t' -v m="$1" '$1 == m && $0 !~ /^#/ {
      print $2, $3, ($4 == "" ? $2 : $4), ($5 == "" ? $2 : $5), ($6 == "" ? 2 * $2 : $6); exit }' "$f")
    if [ -n "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 0
}

_ledger_warn() { printf 'ledger: %s\n' "$*" >&2; }

# _ledger_inode <path>: prints its inode number; false when there is none.
_ledger_inode() {
  local i
  # GNU stat, else BSD stat (GNU reads -f as "file system" and succeeds with other output)
  i=$(stat -c %i "$1" 2>/dev/null) || i=$(stat -f %i "$1" 2>/dev/null) || return 1
  [[ $i =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$i"
}

# _ledger_owner <lock dir>: prints the pid in its owner file; false when there is none.
_ledger_owner() {
  local o
  o=$(cat "$1/owner" 2>/dev/null) && [[ $o =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$o"
}

# _ledger_stale <lock dir>: true when the pid in its owner file is dead and still the owner;
# without such a pid, when it is the same directory (inode), still without one, after
# LEDGER_OWNERLESS_WAIT seconds. No clock, no mtime. A lock that is gone is not stale.
_ledger_stale() {
  local i o
  i=$(_ledger_inode "$1") || return 1
  if ! o=$(_ledger_owner "$1"); then
    sleep "${LEDGER_OWNERLESS_WAIT:-1}"
    if ! _ledger_owner "$1" >/dev/null; then
      [ "$(_ledger_inode "$1")" = "$i" ]
      return
    fi
    i=$(_ledger_inode "$1") || return 1
    o=$(_ledger_owner "$1") || return 1
  fi
  # The owner may have released and exited since it was read. A dead process cannot
  # release, so the same pid in the same directory afterwards means abandoned.
  ! kill -0 "$o" 2>/dev/null && [ "$(_ledger_owner "$1")" = "$o" ] &&
    [ "$(_ledger_inode "$1")" = "$i" ]
}

# _ledger_reap <lock dir>: removes it if it is still stale; true when it did. Only the holder
# of <lock dir>.reap removes another writer's lock, and it checks again while holding
# it: an earlier check may be about a lock that was since removed and taken afresh. It removes
# owner only if that names a dead pid (checked as in _ledger_stale): one published after an
# ownerless verdict stays, and rmdir, which fails on a non-empty directory, decides.
_ledger_reap() {
  local rc=1 o
  mkdir "$1.reap" 2>/dev/null || return 1
  if _ledger_stale "$1"; then
    rm -f "$1"/owner.* 2>/dev/null
    if o=$(_ledger_owner "$1") && ! kill -0 "$o" 2>/dev/null &&
      [ "$(_ledger_owner "$1")" = "$o" ]; then
      rm -f "$1/owner" 2>/dev/null
    fi
    rmdir "$1" 2>/dev/null && rc=0
  fi
  rmdir "$1.reap" 2>/dev/null || true
  return "$rc"
}

# ledger_append <json record>: appends it as one line. Always returns 0: the ledger never
# fails its caller; what goes wrong is a warning on stderr.
ledger_append() {
  local line dir lock spill me n=0 max=${LEDGER_LOCK_TRIES:-100}
  # -s: exactly one value, so the record cannot become several lines
  if ! printf '%s' "${1:-}" | jq -es 'length == 1 and (.[0] | type == "object" and .v == 1
      and (.kind | type == "string") and (.t | type == "string"))' >/dev/null 2>&1; then
    _ledger_warn "not a ledger record, not written"
    return 0
  fi
  if ! line=$(printf '%s' "$1" | jq -c . 2>/dev/null); then
    _ledger_warn "could not compact the record, not written"
    return 0
  fi
  dir=$(ledger_dir)
  if ! mkdir -p "$dir" 2>/dev/null; then
    _ledger_warn "cannot create $dir, record not written"
    return 0
  fi
  lock=$dir/ledger.lock.d
  # this shell's pid: $$ is the parent's in a subshell, and bash 3.2 has no BASHPID
  me=$(exec sh -c 'echo "$PPID"')
  while [ "$n" -lt "$max" ]; do
    if mkdir "$lock" 2>/dev/null; then
      # linked into place: owner appears complete or not at all, and link(2) never
      # replaces another writer's
      { printf '%s\n' "$me" >"$lock/owner.$me" &&
        ln "$lock/owner.$me" "$lock/owner"; } 2>/dev/null || true
      rm -f "$lock/owner.$me" 2>/dev/null
      if [ "$(_ledger_owner "$lock")" = "$me" ]; then
        { printf '%s\n' "$line" >>"$dir/ledger.jsonl"; } 2>/dev/null ||
          _ledger_warn "cannot write $dir/ledger.jsonl, record not written"
        if [ "$(_ledger_owner "$lock")" = "$me" ]; then
          # renamed away first: the lock is never seen without its owner on the way out
          if mv "$lock" "$lock.free.$me" 2>/dev/null; then
            rm -rf "$lock.free.$me"
          else
            rm -f "$lock/owner" 2>/dev/null
            rmdir "$lock" 2>/dev/null || true
          fi
        fi
        return 0
      fi
      # the lock was taken from this writer, or its owner could not be published: a failed
      # try. An empty lock left here would cost every waiter the ownerless wait; rmdir
      # removes only an empty one, and a writer that loses its empty lock this way fails
      # its own owner check and retries
      rmdir "$lock" 2>/dev/null || true
      n=$((n + 1))
      sleep 0.05
      continue
    fi
    n=$((n + 1))
    # a removed stale lock is retried at once
    if _ledger_stale "$lock" && _ledger_reap "$lock"; then continue; fi
    sleep 0.05
  done
  if mkdir -p "$dir/ledger.d" 2>/dev/null && spill=$(mktemp "$dir/ledger.d/XXXXXX" 2>/dev/null) &&
    { printf '%s\n' "$line" >"$spill"; } 2>/dev/null; then
    _ledger_warn "no lock on $dir/ledger.jsonl, record written to $spill"
  else
    _ledger_warn "no lock and no spill file in $dir, record not written"
  fi
  return 0
}
