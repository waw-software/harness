#!/usr/bin/env bash
#   agent.sh check <run dir> <name> [--cwd <dir>]
#                            what a finished worker delivered, in ~20 lines: its report's
#                            status, failed commands, concerns and out-of-scope needs, the
#                            files its brief owns against the worktree's changes, and the
#                            diff --stat of its owned files. It never says "ok": read the diff.
#
# Exit 0 printed, 2 usage, 3 no report or --cwd not in a git work tree. Paths under .ship/
# are ignored; each list shows at most 20 lines.
# A paragraph of the owned-files section starting "At the same time" names others' files: not owned.
set -euo pipefail
unset CDPATH

die() { local code=$1; shift; printf 'agent.sh check: %s\n' "$*" >&2; exit "$code"; }
usage() { die 2 'usage: agent.sh check <run dir> <name> [--cwd <dir>]'; }

rd='' name='' cwd=.
while [ $# -gt 0 ]; do
  case $1 in
    --cwd) [ $# -ge 2 ] && [ -n "$2" ] || usage; cwd=$2; shift 2 ;;
    -*) usage ;;
    *)
      if [ -z "$rd" ]; then rd=$1; elif [ -z "$name" ]; then name=$1; else usage; fi
      shift ;;
  esac
done
[ -n "$rd" ] && [ -n "$name" ] || usage

result=$rd/$name.result.json brief=$rd/$name.brief.md log=$rd/$name.jsonl
if [ ! -f "$result" ] || ! jq -es 'length == 1 and (.[0] | type == "object")' "$result" >/dev/null 2>&1; then
  die 3 "no report: $result is missing or not a JSON object"
fi
top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ] ||
  die 3 "--cwd $cwd is not in a git work tree"
# the top level as --cwd names it, which differs from $top when a symlink leads there
prefix=$(git -C "$cwd" rev-parse --show-prefix)
logical=$(cd "$cwd" && pwd -L)
logical=${logical%/}
logical=${logical%"/${prefix%/}"}

# fsmonitor and hooks are code the worktree controls: off, as in deliver.sh
g() { git -C "$top" -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.quotePath=false --literal-pathspecs "$@"; }

# relative <path>: relative to the top level; nothing for a path under .ship/
relative() {
  local p=$1
  case $p in
    "$top"/*) p=${p#"$top"/} ;;
    "$logical"/*) p=${p#"$logical"/} ;;
  esac
  p=${p#./}
  case $p in ''|.ship|.ship/*) return 0 ;; esac
  printf '%s\n' "$p"
}
relative_lines() { local p; while IFS= read -r p; do relative "$p"; done; }
sorted() { LC_ALL=C sort -u; }
count() { if [ -n "$1" ]; then printf '%s\n' "$1" | wc -l | tr -d ' '; else echo 0; fi; }
# listed <line prefix> <lines>: at most 20 of them
listed() {
  local line n=0
  [ -n "$2" ] || return 0
  while IFS= read -r line; do
    n=$((n + 1))
    [ "$n" -gt 20 ] || printf '%s%s\n' "$1" "$line"
  done <<<"$2"
  [ "$n" -le 20 ] || printf '  ... %d more\n' $((n - 20))
}
# has <lines> <line>
has() { case $'\n'$1$'\n' in *$'\n'"$2"$'\n'*) return 0 ;; esac; return 1; }

# --- the run and its report

role='?' run_status='?' session=-
if [ -f "$rd/runs.tsv" ]; then
  line=$(awk -F'\t' -v n="$name" 'NR > 1 && $2 == n { l = $4 "\t" $6 "\t" $3 } END { if (l != "") print l }' "$rd/runs.tsv")
  [ -z "$line" ] || IFS=$'\t' read -r role run_status session <<<"$line"
fi
printf 'check %s (%s, run %s, session %s)\n' "$name" "$role" "$run_status" "$session"

jq -r '
  def text: tostring | gsub("[[:cntrl:]]+"; " ") | .[0:200];
  def listed: sort | (.[0:20][]), (if length > 20 then "  ... \(length - 20) more" else empty end);
  def section($title): (.[$title] // []) as $l
    | "\($title): \($l | length)", ([$l[] | "  - \(text)"] | listed);
  (.commands_run // []) as $c
  | (if .error != null then "error: \(.error | text)" else "status: \(.status // "?" | text)" end),
    "commands: \([$c[] | select(.result == "pass")] | length) pass, \([$c[] | select(.result == "fail")] | length) fail",
    ([$c[] | select(.result == "fail")
      | "  FAIL \(.command | text)" + (if (.note // "") != "" then " -- \(.note | text)" else "" end)] | listed),
    section("concerns"),
    section("out_of_scope_needs")' "$result"

# --- owned, touched, changed

# the backtick spans with a / or a . in the brief's "Files you own" / "You may write" section
owned_spec=''
if [ -f "$brief" ]; then
  owned_spec=$(awk '
    /^[ \t]*```/ { fence = !fence; next }
    !fence && /^#+ / {
      match($0, /^#+/); level = RLENGTH
      if (own && level <= own) exit
      others = 0
      t = tolower($0)
      if (!own && level <= 4 && (index(t, "files you own") || index(t, "you may write"))) own = level
      next
    }
    /^[ \t]*$/ { others = 0; next }
    tolower($0) ~ /^[ \t]*(([-*+]|[0-9]+[.)])[ \t]+)*at the same time/ { others = 1 }
    own && !others {
      n = split($0, part, "`")
      for (i = 2; i < n; i += 2) if (part[i] !~ /[ \t]/ && part[i] ~ /[\/.]/) print part[i]
    }' "$brief" | relative_lines | sorted)
fi

owns() { # owns <path>: named by the brief, literally or by a glob (* or ?)
  local pat
  [ -n "$owned_spec" ] || return 1
  while IFS= read -r pat; do
    [ "$1" != "$pat" ] || return 0
    case $pat in
      *[*?]*)
        # shellcheck disable=SC2254 # the pattern is a glob on purpose
        case $1 in $pat) return 0 ;; esac ;;
    esac
  done <<<"$owned_spec"
  return 1
}

reported=$(jq -r '(.files_changed // [])[] | .path // empty' "$result" | relative_lines | sorted)
edited=''
if [ -f "$log" ]; then
  edited=$(jq -Rr 'fromjson? | objects | select(.type == "assistant") | .message.content[]? | objects
    | select(.type == "tool_use" and (.name | IN("Edit", "Write", "MultiEdit", "NotebookEdit")))
    | .input.file_path // .input.notebook_path // empty' "$log" | relative_lines)
fi
touched=$(printf '%s\n%s\n' "$edited" "$reported" | sed '/^$/d' | sorted)

status_file=$(mktemp "${TMPDIR:-/tmp}/waw-check.XXXXXX")
trap 'rm -f "$status_file"' EXIT
g status --porcelain=v1 --untracked-files=all -z >"$status_file" || die 3 "git status failed in $top"
entries='' # <XY> <path>
while IFS= read -r -d '' entry; do
  xy=${entry:0:2} path=${entry:3}
  # a rename or copy is followed by its old path
  case $xy in *[RC]*) IFS= read -r -d '' _ || true ;; esac
  case $path in .ship/*) continue ;; esac
  entries+="$xy ${path//$'\n'/?}"$'\n'
done <"$status_file"

changed=$(printf '%s' "$entries" | cut -c4- | sorted)
mine='' outside='' other='' tracked=() new=()
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  path=${entry:3}
  if owns "$path"; then
    mine+=$path$'\n'
    if [ "${entry:0:2}" = '??' ]; then new+=("$path"); else tracked+=("$path"); fi
  elif has "$touched" "$path"; then outside+=$path$'\n'
  else other+=$path$'\n'
  fi
done < <(printf '%s' "$entries" | LC_ALL=C sort -k 1.4)

missing=''
while IFS= read -r path; do
  [ -z "$path" ] || has "$changed" "$path" || missing+=$path$'\n'
done <<<"$reported"

if [ -f "$brief" ]; then
  printf 'owned: %s files (%s)\n' "$(count "$owned_spec")" "$brief"
  label='  OUTSIDE  '
else
  echo 'owned: unknown (no brief)'
  label='  touched  '
fi
printf 'worktree changes: %s\n' "$(count "$changed")"
listed '  owned    ' "${mine%$'\n'}"
listed "$label" "${outside%$'\n'}"
listed '  other    ' "${other%$'\n'}"
listed '  missing  ' "${missing%$'\n'}"

# --- what to read

# the base of the summary and of the suggested diff: the empty tree before the first commit
base=HEAD
g rev-parse -q --verify HEAD >/dev/null || base=$(g hash-object -t tree /dev/null)
echo 'diff --stat (owned):'
if [ ${#tracked[@]} -gt 0 ]; then
  # the last line is git's summary: kept when the file lines are cut
  g diff --no-ext-diff --no-textconv --stat=160 "$base" -- "${tracked[@]}" |
    awk 'NR > 1 { if (NR <= 21) print last; } { last = $0 } END { if (NR > 21) printf "  ... %d more\n", NR - 21; if (NR) print last }'
fi
if [ ${#new[@]} -gt 0 ]; then
  n=0
  for path in "${new[@]}"; do
    n=$((n + 1))
    [ "$n" -le 20 ] || continue
    lines=0
    # a link is not followed: it may lead out of the worktree
    [ -L "$top/$path" ] || [ ! -f "$top/$path" ] || lines=$(awk 'END { print NR }' <"$top/$path")
    printf ' new %s (%s lines)\n' "$path" "$lines"
  done
  [ "$n" -le 20 ] || printf '  ... %d more\n' $((n - 20))
fi

# quoted <path...>: space separated, shell-quoted where a name needs it (the line gets pasted)
quoted() {
  local p out=''
  for p in "$@"; do
    case $p in *[!A-Za-z0-9._/@+-]*) p=$(printf '%q' "$p") ;; esac
    out+=" $p"
  done
  printf '%s' "${out# }"
}
if [ ${#tracked[@]} -gt 0 ] && [ ${#new[@]} -gt 0 ]; then
  printf 'next: read the diff: git diff %s -- %s; and the new files: %s\n' "$base" "$(quoted "${tracked[@]}")" "$(quoted "${new[@]}")"
elif [ ${#tracked[@]} -gt 0 ]; then
  printf 'next: read the diff: git diff %s -- %s\n' "$base" "$(quoted "${tracked[@]}")"
elif [ ${#new[@]} -gt 0 ]; then
  printf 'next: read the new files: %s\n' "$(quoted "${new[@]}")"
else
  echo 'next: no owned file changed'
fi
