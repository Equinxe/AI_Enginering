#!/usr/bin/env bash
# IA Engineering — Claude Code SessionStart hook (matcher: startup|resume|clear|compact)
#
# Mechanically enforces Core/AGENT_CONDUCT.md, Read First: whatever this hook
# prints to stdout is added to the model's context at the start of the
# session, so the reading order is not something the model has to remember —
# it is the first thing it sees. It prints the pointers and the *current*
# state, never a copy of CLAUDE.md (one fact, one place — Templates/SESSION_STATE.md).
#
# ITS BUDGET (WU-IAENG-452, issue #515). The whole hook took 7.5 to 16.9 s
# under load and did all its work again on every /clear and compaction. It
# now has a budget, stated and measured in hooks/README.md (Session Start
# Budget) and Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md, and a timeout
# in settings.example.json above it. On startup and resume it runs every
# check. On clear and compact it runs what those events need: the read-first
# pointers, SESSION_STATE (Next Step, Blocked On, its freshness warnings), the
# parallel-agent cap and the repository state, all read again, since a
# /clear or a compaction is when they are read back (#304, AC2). The tier map
# and the agents check come from the result the last full run kept, when
# nothing it read has changed since (The Tier Map and Agents, Kept, below),
# and from the generator otherwise. The drift check and the context-alert
# threshold check are not run: they read the framework's installation and the
# runtime's environment, which neither event changes, and the startup or
# resume of the same session already said what they found.

# This hook's own directory, never the working directory (issue #344). It is
# taken from $0 when $0 holds a / or \, because the environment cannot set $0.
# A bare $0 means bash found the hook through PATH or in the working
# directory, where dirname "$0" would name the working directory; then
# BASH_SOURCE[0], the path bash found, is used. BASH_SOURCE is not taken first
# because bash 5.3 imports it from the environment (SEC-IAENG-400-01). Both
# separators count, as Git Bash's dirname reads both. Every file this hook
# loads or runs comes from here.
HOOKS_DIR="$0"
case "$HOOKS_DIR" in */*|*\\*) ;; *) HOOKS_DIR="${BASH_SOURCE[0]}" ;; esac
case "$HOOKS_DIR" in
  */*|*\\*) HOOKS_DIR="${HOOKS_DIR%[/\\]*}" ;;
  *) HOOKS_DIR=. ;;
esac
# shellcheck source=lib.sh
. "$HOOKS_DIR/lib.sh"

BASE="${CLAUDE_PROJECT_DIR:-.}"
ROOT=""
iaeng_framework_root_to ROOT
# The framework's path without its trailing slashes, so every path printed
# from it reads <root>/Templates/..., never <root>//Templates/... (#589). A
# root, / or a drive's C:/, keeps its slash: without it, it names another place.
while [[ $ROOT == ?*/ && $ROOT != *:/ ]]; do ROOT="${ROOT%/}"; done
STATE="$BASE/.ia-engineering/SESSION_STATE.md"
# The state file, tested once for items 1 and 2 (#589, CR-469-13): file, a
# regular file that can be read (through a link too); none, no entry at all;
# other, an entry that is neither, a dangling link, a directory, or a file
# that cannot be read. create-session-state.sh refuses wherever an entry
# exists, so item 1 reads "other" as existing, and item 2 says what it is.
SS_STATE="none"
if [ -f "$STATE" ] && [ -r "$STATE" ]; then
  SS_STATE="file"
elif [ -e "$STATE" ] || [ -L "$STATE" ]; then
  SS_STATE="other"
fi

# The event (WU-IAENG-452). lib.sh has read the payload; its "source" is
# matched in the shell, no process. A JSON string cannot hold an unescaped
# quote, so no value inside another field can pass for this one. Only clear
# and compact take the shorter path; any other source, none, or a payload
# that cannot be read runs every check, as before. The white space is JSON's
# own four bytes, written out: Git for Windows' bash reads [[:space:]] under
# LC_ALL=C as Latin-1, where it also holds 0xA0.
SS_LIGHT=0
SS_COMPACT=0
SS_RE_SOURCE=$'"source"[ \t\r\n]*:[ \t\r\n]*"(clear|compact)"'
if [[ $IAENG_INPUT =~ $SS_RE_SOURCE ]]; then
  SS_LIGHT=1
  [ "${BASH_REMATCH[1]}" = compact ] && SS_COMPACT=1
fi

# a_flat <text> — A_FLAT is the text with every control character a space,
# the C1 pairs \xc2\x80 to \xc2\x9f included, read byte by byte as the record
# sanitiser reads them (SEC-IAENG-358-01): what is printed of a path never
# carries a terminal escape into the session.
a_flat() {
  local LC_ALL=C c1=$'\xc2'
  A_FLAT="${1//[[:cntrl:]]/ }"
  A_FLAT="${A_FLAT//"$c1"[$'\x80'-$'\x9f']/ }"
}
# a_sq <text> — A_SQ is the text as one single-quoted shell word, so a path
# with a space runs as printed.
a_sq() {
  local q="'" e="'\\''"
  A_SQ="$q${1//"$q"/"$e"}$q"
}
# a_word <path> — A_WORD is the path as one shell word that runs as printed
# (issue #417): flattened, and single-quoted only when it holds a character a
# shell reads specially, a space included. An absolute path printed bare
# split at the space of C:/Users/<my name>/... and exited 127. No process.
a_word() {
  a_flat "$1"; A_WORD="$A_FLAT"
  case "$A_WORD" in
    *[!A-Za-z0-9_./:=,+@%-]*) a_sq "$A_WORD"; A_WORD="$A_SQ" ;;
  esac
}
# a_cmd <framework file> — A_CMD_WORD is that file as one shell word that
# runs as printed from the project root: ./<its path from the project root>
# when the framework is inside the project, its own path otherwise (a_word).
a_cmd() {
  local p="$1"
  case "$p" in "$BASE"/*) p="./${p#"$BASE"/}" ;; esac
  a_word "$p"; A_CMD_WORD="$A_WORD"
}

# ss_unfilled <text> — true when the text is one bracketed span and nothing
# else, the shape of a template placeholder: "[The very next concrete
# action ...]". Text of its own that merely opens with a bracket, "[WU-12]
# merge it", has a "]" before its end and is not one (issue #367). The
# shape is all it reads, so an entry of the project's own written wholly in
# brackets, "[PR #12 waiting for the Director]", has it too: SS_FIRST is the
# text's first line, cut at 160 bytes, which the line then shows, so such an
# entry is read, not hidden.
ss_unfilled() {
  local t="$1"
  [ "${#t}" -ge 2 ] && [ "${t:0:1}" = "[" ] && [ "${t: -1}" = "]" ] || return 1
  SS_FIRST="${1%%$'\n'*}"
  [ "${#SS_FIRST}" -gt 160 ] && SS_FIRST="${SS_FIRST:0:160}..."
  t="${t:1:${#t}-2}"
  [[ "$t" != *"]"* ]]
}

echo "IA Engineering — read first, then say in one line what you read and what you are about to do (Core/AGENT_CONDUCT.md, Read First):"
echo

# Whether the project is a git work tree, asked once: the contract, the
# freshness warning and the repository state below need it. git status, whose
# output the repository state prints, is run here; git rev-parse only when it
# fails, and decides as it decided when it ran first, as stop-gate.sh does: a
# bare repository fails git status but rev-parse --is-inside-work-tree exits
# 0 there, so it still gets the freshness check and an empty repository
# state. A work tree is where git status printed its branch line: GS_OUT.
GIT_WT=0
GS_OUT="$(git -C "$BASE" status --short --branch 2>/dev/null)" && GIT_WT=1
if [ "$GIT_WT" -eq 0 ]; then
  GS_OUT=""
  git -C "$BASE" rev-parse --is-inside-work-tree >/dev/null 2>&1 && GIT_WT=1
fi

# --- CLAUDE.md ---------------------------------------------------------
# Mirrors the SESSION_STATE branch below: a project that has not yet
# finished Workflows/ONBOARDING.md Step 1 has no CLAUDE.md yet, and
# asserting one exists — as this line unconditionally did before
# WU-IAENG-302 — misleads the very first thing the model reads in the
# session. Nor does it say the project skipped Workflows/PROJECT_BOOTSTRAP.md
# Phase B: an existing project that adopts the framework has no Phase A or B,
# so that line sent it to a workflow that does not apply (issue #367). Both
# routes are named, since the hook cannot tell them apart.
#
# THE CONTRACT AS THE INSTALLER SEES IT (WU-IAENG-469, issue #560). The
# first adopter of v0.0.16 merged more than thirty Pull Requests with no
# CLAUDE.md, and this line said, neutrally, that the DevOps Engineer writes it
# "after the adoption commit". The contract is read here as
# setup-project-bootstrap.sh reads it (its step 3): CLAUDE.md or
# .claude/CLAUDE.md, whatever the letter case of the file name, is the
# contract; with neither, an AGENTS.md (at the root, in .claude/, or anywhere
# git lists one, tracked or not yet, the framework's directory left out) means
# the installer writes no CLAUDE.md, and a framework that is not in a
# directory of its own inside the project means it refuses. With no contract,
# commits that landed since the adoption commit turn the line into a
# WARNING; the command it gives is the one that writes what is missing, and
# only where it would. tests/run.sh holds the hook and the installer to the
# same answer on the same fixtures.
#
# THE ADOPTION COMMIT is the oldest commit of HEAD's history that added
# .ia-engineering/stack: only the bootstrap writes that file, and the
# adoption commit carries it. Every merge's parents are searched
# (--full-history, #589 item 3): history simplification follows one parent
# a merge is the same as for that path, and hid the adoption commit made on
# a branch when the main line added the same file again. The count is the commits since then that are
# not merges (git rev-list --count --no-merges <adoption>..HEAD), so the
# merge of the adoption's own Pull Request counts none. Not determined, and
# the line stays neutral, when the project is not a work tree, the history is
# shallow (its oldest commit would show every file as added), no commit added
# the stack file (files installed and not committed, or an adoption without
# it), or a git call fails.
#
# COST. Where the contract exists the shell decides alone: a file test, and
# a glob for another letter case. Every git call below runs only where it
# does not exist.
SS_STACKS="node web python go jvm dotnet php generic"   # setup-project-bootstrap.sh's VALID_STACKS
# ss_ci <dir> <name> — SS_CI: the entry <dir>/<name> whatever the letter
# case of <name>, as the installer's found_ci finds it (any kind of entry, the
# exact name tested last); false when there is none. A glob, no process.
ss_ci() {
  local ng=0 nc=0 m
  SS_CI=""
  shopt -q nullglob && ng=1
  shopt -q nocaseglob && nc=1
  shopt -s nullglob nocaseglob
  m=( "$1"/["${2:0:1}"]"${2:1}" )
  [ "$ng" -eq 1 ] || shopt -u nullglob
  [ "$nc" -eq 1 ] || shopt -u nocaseglob
  if [ "${#m[@]}" -gt 0 ]; then
    SS_CI="${m[0]}"
  elif [ -e "$1/$2" ] || [ -L "$1/$2" ]; then
    SS_CI="$1/$2"
  fi
  [ -n "$SS_CI" ]
}
# ss_landed — SS_LANDED: the commits, merges not counted, since the adoption
# commit; empty when that cannot be determined (above).
ss_landed() {
  local sh first n
  SS_LANDED=""
  [ -n "$GS_OUT" ] || return 1
  sh="$(git -C "$BASE" rev-parse --is-shallow-repository 2>/dev/null)" && [ "$sh" = false ] || return 1
  first="$(git -C "$BASE" log --full-history --diff-filter=A --format=%H -- .ia-engineering/stack 2>/dev/null)" || return 1
  first="${first##*$'\n'}"
  [[ $first =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  n="$(git -C "$BASE" rev-list --count --no-merges "$first..HEAD" 2>/dev/null)" && iaeng_is_int "$n" || return 1
  SS_LANDED="$n"
}
# ss_dir <dir> — SS_DIR: <dir> spelled as the installer spells its framework
# and the project, `cd` then `pwd`, logical (PR #588, CR-469-01): a relative
# path, C:\..., C:/... and /c/... become one spelling. False when it cannot
# be entered. The shell's own cd, there and back: no process.
ss_dir() {
  local here="$PWD"
  SS_DIR=""
  CDPATH='' builtin cd -- "$1" 2>/dev/null || return 1
  SS_DIR="$PWD"
  builtin cd -- "$here" 2>/dev/null || return 1
}
# ss_below <dir> <base> — SS_REL: <dir>'s path below <base>, when one of
# <dir>'s parents is <base> itself (test -ef: one device and inode). Under a
# directory Git for Windows mounts, pwd gives C:/... as /tmp/... and /c/...
# as /c/... (DEF-588-04); through a symbolic link, the link's spelling: one
# directory, two spellings no string comparison makes one. False when no
# parent is <base>. The shell's own test, no process.
ss_below() {
  local d="$1" rel=""
  SS_REL=""
  while :; do
    case "$d" in */?*) ;; *) return 1 ;; esac
    rel="${d##*/}${rel:+/$rel}"
    d="${d%/*}"
    if [ "${d:-/}" -ef "$2" ]; then
      SS_REL="$rel"
      return 0
    fi
  done
}
# ss_fw — the framework's place, decided once for items 1 and 2. SS_FW is
# inside, as the installer's FW_REL says, when the framework's directory lies
# below the project's, both resolved (SS_FW_REL: its path from the project
# root); outside when both resolve and it does not; unknown when either
# cannot be entered. SS_FW_DIR is the framework's resolved directory, and
# SS_FW_SAME is 1 when that is the project's own. No process.
SS_FW=""
ss_fw() {
  local base_dir
  [ -n "$SS_FW" ] && return 0
  SS_FW=unknown; SS_FW_REL=""; SS_FW_DIR=""; SS_FW_SAME=0
  ss_dir "$BASE" || return 0
  base_dir="$SS_DIR"
  ss_dir "$ROOT" || return 0
  SS_FW_DIR="$SS_DIR"; SS_FW=outside
  case "$SS_FW_DIR" in
    "${base_dir%/}"/?*) SS_FW_REL="${SS_FW_DIR#"${base_dir%/}"/}"; SS_FW=inside ;;
    *) ss_below "$SS_FW_DIR" "$base_dir" && { SS_FW_REL="$SS_REL"; SS_FW=inside; } ;;
  esac
  [ "$SS_FW" = outside ] && [ "$SS_FW_DIR" -ef "$base_dir" ] && SS_FW_SAME=1
  return 0
}
# a_fw_cmd <path below the framework> — A_CMD_WORD is that framework file as
# one shell word that runs as printed from the project root, built from the
# framework's resolved path as item 1's command is (#589): a trailing slash
# in IAENG_FRAMEWORK no longer prints a doubled one, and /c/... against
# C:/... still gives the path from the project root. The path as given
# (a_cmd) where the framework cannot be resolved.
a_fw_cmd() {
  ss_fw
  if [ "$SS_FW" = inside ]; then
    a_word "./$SS_FW_REL/$1"
  elif [ "$SS_FW_SAME" -eq 1 ]; then
    a_word "./$1"
  elif [ -n "$SS_FW_DIR" ]; then
    a_word "${SS_FW_DIR%/}/$1"
  else
    a_cmd "$ROOT/$1"
    return 0
  fi
  A_CMD_WORD="$A_WORD"
}
# ss_contract_absent — item 1 when the project has no CLAUDE.md in either
# place and the framework's template is found. Prints fixed text, a count,
# the framework's path, and at most one stack word, the recorded one, and
# only when it is, whole, one of SS_STACKS. Where the framework's place is
# unknown (ss_fw), the line stays neutral.
ss_contract_absent() {
  local fw_rel fw agents=0 found spec stack="" r cmd landed after made only made_too loaded
  ss_fw
  fw="$SS_FW"; fw_rel="$SS_FW_REL"
  if ss_ci "$BASE" AGENTS.md || ss_ci "$BASE/.claude" AGENTS.md; then
    agents=1
  elif [ -n "$GS_OUT" ]; then
    spec=(':(icase)AGENTS.md' ':(icase)*/AGENTS.md')
    [ -n "$fw_rel" ] && spec+=(":(exclude)$fw_rel")
    found="$(git -C "$BASE" ls-files --cached --others --exclude-standard -- "${spec[@]}" 2>/dev/null)"
    [ -n "$found" ] && agents=1
  fi
  ss_landed
  landed="$SS_LANDED"
  a_flat "$ROOT"; r="$A_FLAT"
  # The state file, found as the installer finds it: when it exists, the
  # command writes only CLAUDE.md, and there is no state file to write next.
  after=", then the state file"
  made="a minimal CLAUDE.md, then .ia-engineering/SESSION_STATE.md"
  only="those two"
  made_too="CLAUDE.md and the state file"
  if [ "$SS_STATE" != none ]; then
    after=""
    made="a minimal CLAUDE.md (the state file exists and is left as it is)"
    only="that file"
    made_too="CLAUDE.md"
  fi
  local agents_says="The installer writes no CLAUDE.md here: the contract Work Unit writes it from $r/Templates/PROJECT_CLAUDE.md and imports each AGENTS.md in it (that file, A project with an AGENTS.md and no CLAUDE.md; $r/Workflows/ONBOARDING.md Step 1 item 2)."
  if [ "$agents" -eq 1 ] && [ "${landed:-0}" -gt 0 ]; then
    echo "  1. WARNING: this project has an AGENTS.md and no CLAUDE.md, and $landed commit(s), merges not counted, have landed since the adoption commit (the first that added .ia-engineering/stack). $agents_says Do it first$after."
    return
  elif [ "$agents" -eq 1 ]; then
    echo "  1. CLAUDE.md does not exist yet, and this project has an AGENTS.md. $agents_says"
    return
  elif [ "${landed:-0}" -eq 0 ] || [ "$fw" = unknown ]; then
    echo "  1. CLAUDE.md does not exist yet. The DevOps Engineer writes it from $ROOT/Templates/PROJECT_CLAUDE.md after the adoption commit ($ROOT/Workflows/ONBOARDING.md Step 1 item 2): from the Project Charter and the Stack Decision ADR in a new project, from the project's code, its existing documents and the Director in an existing one."
    return
  fi
  # Claude Code loads a CLAUDE.local.md, and the framework holds it personal,
  # never the contract (Templates/PROJECT_CLAUDE.md): the line says both (#589).
  loaded=", so no contract of this project is loaded in this session or in its subagents"
  [ -f "$BASE/CLAUDE.local.md" ] && loaded=" (its CLAUDE.local.md, which Claude Code loads, is personal, not the contract)"
  local warn="  1. WARNING: no project contract. This project has no CLAUDE.md, no .claude/CLAUDE.md and no AGENTS.md$loaded, and $landed commit(s), merges not counted, have landed since the adoption commit (the first that added .ia-engineering/stack). Write the contract first$after."
  if [ "$fw" = outside ]; then
    echo "$warn The framework is not in a directory of its own inside this project, so setup-project-bootstrap.sh writes no contract here (it exits 1): the DevOps Engineer writes CLAUDE.md from $r/Templates/PROJECT_CLAUDE.md ($r/Workflows/ONBOARDING.md Step 1 item 2)."
    return
  fi
  SS_CONTRACT_CMD=1
  # At most 16 bytes of the first line (CR-469-06), as the sibling hooks bound
  # their reads: the longest stack is 7, so a longer line is no stack.
  if [ -f "$BASE/.ia-engineering/stack" ]; then
    IFS= read -r -n 16 stack < "$BASE/.ia-engineering/stack"
    stack="${stack%$'\r'}"
  fi
  case "$stack" in ''|*[!a-z]*) stack="" ;; esac
  case " $SS_STACKS " in *" $stack "*) ;; *) stack="" ;; esac
  a_word "./$fw_rel/Adapters/scripts/setup-project-bootstrap.sh"
  if [ -n "$stack" ]; then
    cmd="run $A_WORD $stack, which"
  else
    cmd="run $A_WORD followed by this project's stack, one of $SS_STACKS (.ia-engineering/stack does not hold one of them as its whole first line); it"
  fi
  echo "$warn From the project root, $cmd writes $made, and overwrites nothing. On a project whose installation is complete it writes only $only; any other installed file that is missing (a Dockerfile or a workflow removed on purpose, say) it writes again, so read git status after it. Where installed files differ from the framework's, as after an upgrade, it still writes $made_too, then lists those files under \"Problems reported\" and exits non-zero: that exit does not undo the contract, so commit CLAUDE.md all the same, and handle each listed file as that report says. Commit CLAUDE.md, never the state file; the contract Work Unit completes it as its To Complete section says ($r/Workflows/ONBOARDING.md Step 1 item 2)."
}
SS_CONTRACT=1
SS_CONTRACT_CMD=0
if [ -f "$BASE/CLAUDE.md" ]; then
  echo "  1. CLAUDE.md — the project's stable contract."
elif ss_ci "$BASE" CLAUDE.md && [ "${SS_CI##*/}" = CLAUDE.md ]; then
  echo "  1. CLAUDE.md — the project's stable contract."   # not a regular file, as the installer counts it
elif [ -n "$SS_CI" ]; then
  echo "  1. CLAUDE.md, its name in another letter case here — the project's stable contract."
elif ss_ci "$BASE/.claude" CLAUDE.md; then
  echo "  1. .claude/CLAUDE.md — the project's stable contract."
elif [ -n "$ROOT" ] && [ -f "$ROOT/Templates/PROJECT_CLAUDE.md" ]; then
  SS_CONTRACT=0
  ss_contract_absent
else
  SS_CONTRACT=0
  echo "  1. CLAUDE.md does not exist yet and the framework's template was not found (looked for Core/AGENT_CONDUCT.md at ., ia-engineering/, \$IAENG_FRAMEWORK)."
fi

if [ "$SS_STATE" = file ]; then
  echo "  2. .ia-engineering/SESSION_STATE.md — where things actually stand. Never committed."
  # One awk reads the file once (WU-IAENG-452), where a grep, a sed and two
  # awk read it before: the first "_Last updated:" line, tagged L, then the
  # Next Step's lines, each tagged N, then Blocked On's, each tagged B. A
  # line's ending CR is dropped before it is tagged. The header line is then
  # cut of its leading and trailing "_" as the sed cut it; with the CR gone
  # first, a CRLF file gives the same line on every platform (Git for
  # Windows' grep dropped that CR and Linux's kept it). A section line is
  # never empty (NF), so a tag always begins a line, and the shell takes the
  # three parts apart by parameter expansion: no loop over the lines, so a
  # long section costs no more than its length.
  SS_PARTS="$(awk '
    { line = $0; sub(/\r$/, "", line) }
    !have_last && line ~ /^_Last updated:/ { last = line; have_last = 1 }
    /^## Next Step/ { fn = 1; fb = 0; next }
    /^## Blocked On/ { fb = 1; fn = 0; next }
    /^## / { fn = 0; fb = 0 }
    { $0 = line }
    fn && NF { n[++nn] = $0 }
    fb && NF { b[++nb] = $0 }
    END {
      sub(/^_/, "", last); sub(/_$/, "", last)
      print "L" last
      for (i = 1; i <= nn; i++) print "N" n[i]
      for (i = 1; i <= nb; i++) print "B" b[i]
    }' "$STATE")"
  LAST="${SS_PARTS%%$'\n'*}"; LAST="${LAST#L}"
  SS_REST=""
  case "$SS_PARTS" in *$'\n'*) SS_REST=$'\n'"${SS_PARTS#*$'\n'}" ;; esac
  SS_NPART="${SS_REST%%$'\n'B*}"
  SS_BPART="${SS_REST#"$SS_NPART"}"
  NEXT="${SS_NPART//$'\n'N/$'\n'}"; NEXT="${NEXT#$'\n'}"
  BLOCKED="${SS_BPART//$'\n'B/$'\n'}"; BLOCKED="${BLOCKED#$'\n'}"
  [ -n "$LAST" ] && echo "     $LAST"
  # Each section read whole, its line-ending CRs dropped, so a placeholder
  # is seen as one even past the lines shown. A section shaped as the
  # template's placeholder is read as unfilled: copied as it stood, it read
  # as the Next Step to take (issue #367). Its first line is still shown,
  # since the shape alone cannot tell the placeholder from an entry written
  # in brackets. At most five lines of the Next Step and three of Blocked On
  # are shown, cut in the shell.
  if [ -n "$NEXT" ] && ss_unfilled "$NEXT"; then
    echo "     Next Step: read as not filled in: one bracketed text, the shape of the template's placeholder. It begins: $SS_FIRST"
    echo "       Write the next concrete step there, outside brackets."
  elif [ -n "$NEXT" ]; then
    echo "     Next Step, as recorded:"
    n_i=0
    while IFS= read -r n_l && [ "$n_i" -lt 5 ]; do
      printf '       %s\n' "$n_l"; n_i=$((n_i + 1))
    done <<< "$NEXT"
  fi
  # Nothing is said when a line of it begins "Nothing" or "[Nothing", in any
  # letter case, as the grep it replaces read it. BLOCKED was read above.
  shopt -s nocasematch
  case $'\n'"$BLOCKED" in
    $'\n'|*$'\n'nothing*|*$'\n''[nothing'*) ;;
    *)
      if ss_unfilled "$BLOCKED"; then
        echo "     Blocked On: read as not filled in: one bracketed text, the shape of the template's placeholder. It begins: $SS_FIRST"
        echo "       Write there, outside brackets, what waits on whom, or \"Nothing\"."
      else
        echo "     Blocked on:"
        n_i=0
        while IFS= read -r n_l && [ "$n_i" -lt 3 ]; do
          printf '       %s\n' "$n_l"; n_i=$((n_i + 1))
        done <<< "$BLOCKED"
      fi ;;
  esac
  shopt -u nocasematch

  # mtime is computed once and used by both Warning 1 and Warning 2: it is
  # the file's own record of when it was last touched, independent of
  # whether the header inside it was updated in the same edit (Warning 2
  # exists because it often was not). The by-name helpers set a variable
  # and start no subshell around their own command (lib.sh).
  STATE_MTIME=""
  iaeng_file_mtime_to STATE_MTIME "$STATE"

  # --- Warning 1: behind the repository -----------------------------------
  # A future HEAD_TS (clock skew, or a deliberately future-dated commit) is
  # never compared against mtime at all: a clamp-and-compare against a
  # live-read "now" looked right (a file touched in the same second passed)
  # but was not — "now" moves forward on every invocation while mtime stays
  # fixed, so it silently re-warned a second later with no edit made. A
  # future HEAD_TS is instead reported as its own, distinct condition.
  if [ -n "$STATE_MTIME" ] && [ "$GIT_WT" -eq 1 ]; then
    HEAD_TS=""; NOW=""
    iaeng_head_commit_time_to HEAD_TS "$BASE"
    iaeng_now_to NOW
    if [ -n "$HEAD_TS" ] && [ -n "$NOW" ] && [ "$HEAD_TS" -gt "$NOW" ]; then
      HEAD_CDATE="$(git -C "$BASE" log -1 --format=%cd 2>/dev/null)"
      echo "     WARNING: HEAD's last commit is dated after the system clock ($HEAD_CDATE vs. $(date 2>/dev/null)) — cannot verify SESSION_STATE.md's freshness; check it by hand."
    elif [ -n "$HEAD_TS" ] && [ "$STATE_MTIME" -lt "$HEAD_TS" ]; then
      BEHIND="$(git -C "$BASE" rev-list --count --since="@$STATE_MTIME" HEAD 2>/dev/null)"
      if [ -n "$BEHIND" ] && iaeng_is_int "$BEHIND"; then
        echo "     WARNING: SESSION_STATE.md is $BEHIND commit(s) behind the repository — refresh it before acting."
      else
        echo "     WARNING: SESSION_STATE.md is behind the repository (commit count unavailable) — refresh it before acting."
      fi
    fi
  fi

  # --- Warning 2: header not refreshed on the last edit -------------------
  # The header is free-text ("DD Month YYYY, morning/evening by ..."), so
  # this parses defensively: an unparsable header is reported as such, never
  # silently skipped — that silence is exactly the failure mode this Work
  # Unit exists to catch (the header can go stale while the body keeps
  # moving, and nothing said so).
  # The date is the header's first "D(D) Month YYYY", matched by the shell
  # where grep -oE and head matched it, the same leftmost match under the C
  # locale lib.sh sets. The file's day is its mtime's, read by bash's own
  # clock (printf '%()T', bash 4.2 and later, local time as date -r gives
  # it), with date -r kept for an older bash.
  if [ -n "$STATE_MTIME" ]; then
    HEADER_DATE=""
    [[ $LAST =~ [0-9]{1,2}\ [A-Za-z]+\ [0-9]{4} ]] && HEADER_DATE="${BASH_REMATCH[0]}"
    if [ -n "$HEADER_DATE" ]; then
      HEADER_YMD=""; MTIME_YMD=""
      iaeng_ymd_from_header_date_to HEADER_YMD "$HEADER_DATE"
      printf -v MTIME_YMD '%(%Y-%m-%d)T' "$STATE_MTIME" 2>/dev/null
      [[ $MTIME_YMD =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || MTIME_YMD="$(date -r "$STATE" +%Y-%m-%d 2>/dev/null)"
      if [ -n "$HEADER_YMD" ] && [ -n "$MTIME_YMD" ]; then
        if [[ "$HEADER_YMD" < "$MTIME_YMD" ]]; then
          echo "     WARNING: the _Last updated: header ($HEADER_DATE) was not refreshed on the file's last edit ($MTIME_YMD) — update it every time the body changes."
        fi
      else
        echo "     WARNING: the _Last updated: header's date could not be parsed for freshness comparison — verify it was refreshed by hand."
      fi
    else
      echo "     WARNING: no parsable date found in the _Last updated: header — verify it was refreshed by hand."
    fi
  fi

  # No size check. SESSION_STATE.md has no size limit, by Director decision
  # (22 October 2026): it is the agent's memory of what was done, and the
  # one file allowed to grow long and keep its history. The 15,000-character
  # warning that stood here (WU-IAENG-287) was removed by WU-IAENG-368.
elif [ "$SS_STATE" = other ]; then
  echo "  2. .ia-engineering/SESSION_STATE.md exists but is not a readable file (a dangling link, a directory, or a file this session cannot read), so it is not read here and create-session-state.sh will not write over it: make it a readable file, or move it aside and create it again."
else
  if [ -n "$ROOT" ] && [ -f "$ROOT/Templates/SESSION_STATE.md" ]; then
    a_fw_cmd Adapters/scripts/create-session-state.sh
    # One order, contract first (WU-IAENG-469, #560): with no contract, this
    # line came back after every compaction asking for the state file
    # "before any other action", against the Director's order.
    SS_WHEN="Create it before any other action"
    if [ "$SS_CONTRACT" -eq 0 ] && [ "$SS_CONTRACT_CMD" -eq 1 ]; then
      SS_WHEN="Create it after the contract, item 1, not before; the command item 1 gives writes it too. On its own"
    elif [ "$SS_CONTRACT" -eq 0 ]; then
      SS_WHEN="Create it after the contract, item 1, not before"
    fi
    # No commit yet (WU-IAENG-470, #570 F1): that command refuses until the
    # first commit, and this line asked for the file "before any other
    # action" there. It now says when the file comes. git status's own
    # branch line tells a project with no commit: no process.
    case "$GS_OUT" in
      '## No commits yet on '*)
        SS_WHEN="This project has no commit yet, and the command this line gives refuses before the first commit, so do not create it now. The installation writes it (setup-project-bootstrap.sh); otherwise it comes after the adoption commit"
        [ "$SS_CONTRACT" -eq 0 ] && SS_WHEN="$SS_WHEN, once the contract, item 1, exists"
        echo "  2. .ia-engineering/SESSION_STATE.md does not exist. $SS_WHEN: then, from the project root, run $A_CMD_WORD, which writes the Template block of $ROOT/Templates/SESSION_STATE.md with today's date; it is gitignored and refused by the pre-commit hook." ;;
      *)
        echo "  2. .ia-engineering/SESSION_STATE.md does not exist. $SS_WHEN: from the project root, run $A_CMD_WORD, which writes the Template block of $ROOT/Templates/SESSION_STATE.md with today's date (after the project's first commit); it is gitignored and refused by the pre-commit hook." ;;
    esac
  else
    echo "  2. .ia-engineering/SESSION_STATE.md does not exist and the framework's template was not found (looked for Core/AGENT_CONDUCT.md at ., ia-engineering/, \$IAENG_FRAMEWORK)."
  fi
fi
echo "  3. The Employee Brief for the Work Unit, and the Standards it names."
# The conduct is read in full, and read again after a compaction, which keeps
# a summary of the work and drops the rules (WU-IAENG-471, #561; its section
# Re-reading This Conduct). Only compact adds the second line.
if [ -n "$ROOT" ] && [ -f "$ROOT/Core/MAIN_AGENT_CONDUCT.md" ]; then
  echo "  The Main Agent reads $ROOT/Core/MAIN_AGENT_CONDUCT.md in full before it dispatches anything, at the start of a session and again after every compaction, and follows it: delegate every Work Unit to its named Employee, and present the plan to the Director before executing."
  if [ "$SS_COMPACT" -eq 1 ]; then
    echo "  This start follows a compaction: re-read it in full now, compare what was done since the last reading with it, and say \"Re-read: MAIN_AGENT_CONDUCT. Deviations: none.\" or the list, each written in .ia-engineering/SESSION_STATE.md with what ends it."
  fi
fi

# --- The parallel-agent cap, where every session starts (WU-IAENG-452, #486)
# The Director's review of develop at 67ad444 (finding 13, part ii) asked
# that every session see the cap where it starts. The numbers are read from
# Core/ORCHESTRATION.md's own paragraph (Dispatch Rules, "Parallel-agent
# cap."), never written here, so the line says what Core says and changes
# when Core does. Read by the shell (read and [[ =~ ]], up to that line), no
# process. The v0.0.15 clause and the main-session clause are said only while
# Core says them. A paragraph in which the first number cannot be read gives
# the pointer alone, never a number of this hook's own.
CAP_DOC="${ROOT:+$ROOT/Core/ORCHESTRATION.md}"
if [ -n "$CAP_DOC" ] && [ -f "$CAP_DOC" ]; then
  CAP_PARA=""
  while IFS= read -r c_l || [ -n "$c_l" ]; do
    case "$c_l" in '**Parallel-agent cap.**'*) CAP_PARA="${c_l%$'\r'}"; break ;; esac
  done < "$CAP_DOC"
  CAP_SHOWN="Core/ORCHESTRATION.md"
  case "$ROOT" in "$BASE") ;; "$BASE"/*) CAP_SHOWN="${ROOT#"$BASE"/}/$CAP_SHOWN" ;; *) CAP_SHOWN="$ROOT/$CAP_SHOWN" ;; esac
  CAP_SHOWN="${CAP_SHOWN#./}"
  a_flat "$CAP_SHOWN"; CAP_SHOWN="$A_FLAT"
  if [[ $CAP_PARA =~ At\ most\ ([0-9]{1,3})\ subagents\ run\ at\ once\ per\ machine ]]; then
    CAP_TXT="Parallel-agent cap: at most ${BASH_REMATCH[1]} subagents at once on this machine, Employees included, counting those of every Claude Code session on it"
    if [[ $CAP_PARA =~ runs\ a\ framework\ at\ (v[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4})\ or\ earlier,\ the\ cap\ is\ ([0-9]{1,3}) ]]; then
      CAP_TXT="$CAP_TXT; ${BASH_REMATCH[2]} while any session on it runs the framework at ${BASH_REMATCH[1]} or earlier"
    fi
    if [[ $CAP_PARA == *'Every main session open on the machine beyond the first lowers the cap by one.'* ]]; then
      CAP_TXT="$CAP_TXT; one fewer for each main session beyond the first"
    fi
    echo "  $CAP_TXT. At or above the cap, a dispatch waits and the Main Agent tells the Director what waits ($CAP_SHOWN, Step 4, Dispatch Rules)."
  else
    echo "  Parallel-agent cap: read it in $CAP_SHOWN, Step 4, Dispatch Rules, before your first dispatch."
  fi
fi
echo

# --- Tier map in force (WU-IAENG-336) ----------------------------------------
# The project's tier map decides which concrete model each tier runs on. The
# two default tiers reach the session through the generated agents' model:
# lines; the override-only tiers (Lightweight, Frontier) reached it nowhere —
# they were printed in generate-agents.sh's summary and then lost, so a Main
# Agent applying a Lightweight Tier Override in a project mapping every tier
# to claude-opus-5-5 dispatched with "sonnet" (issue #212). The mapping is
# resolved by the generator itself (--print-tier-map: flags > file > target
# defaults), never re-parsed here, so there is one parser and one set of
# defaults. A file the generator refuses is reported, not skipped: a session
# told nothing would go back to inventing a model.
#
# The same call checks the agents (WU-IAENG-434): --check --quick, below. Run
# from the project, with --project ., so the command it prints to regenerate
# them runs as printed from where a session works.
GEN="${ROOT:+$ROOT/Adapters/ai-runtimes/generate-agents.sh}"

# --- The user's cache directory (WU-IAENG-359, shared since WU-IAENG-452) ---
# The user's cache directory, or, when that lies inside the project (a $HOME
# that is itself a repository, a dev container), a per-user one in $TMPDIR;
# never one inside the project (lib.sh, iaeng_cache_dir). The drift check and
# the kept tier map and agents block below use it, and trust it only when the
# user alone can write it (SEC-IAENG-359-01, -03). SS_KEY is the project's
# absolute path, which names this project's files in it.
IA_CACHE=""
SS_KEY=""
if [ -n "$ROOT" ]; then
  D_PRIMARY=""
  if [ -n "${XDG_CACHE_HOME:-}" ]; then
    D_PRIMARY="$XDG_CACHE_HOME/ia-engineering"
  elif [ -n "${HOME:-}" ]; then
    D_PRIMARY="$HOME/.cache/ia-engineering"
  fi
  for d_c in "$D_PRIMARY" "${TMPDIR:-/tmp}/ia-engineering-${EUID:-0}"; do
    if [ -n "$d_c" ] && iaeng_cache_dir "$d_c" "$BASE" IA_CACHE; then
      break
    fi
  done
  case "$BASE" in
    /*|[A-Za-z]:*) SS_KEY="$BASE" ;;
    *) SS_KEY="$PWD/$BASE" ;;
  esac
fi

# --- The tier map and agents, kept for /clear and compaction (WU-IAENG-452)
# The block below costs a generator run, the hook's most expensive step. A
# full run (startup, resume, or a clear or compact that finds nothing usable)
# keeps what it printed in the cache directory, as ss-<project>: a format
# line, "project TAB <path>", "inputs TAB <what it read>", the block, and an
# end line. On clear and compact the block is printed from that file, with no
# generator run, only when all of this holds:
#
#   - the file is a regular file the user alone can write, in a directory the
#     user alone can write (iaeng_untrusted), about this project, whole (its
#     end line is there, within 64 KiB);
#   - what the generator reads has not changed since the run that wrote it:
#     no input is newer than the file (test -nt), and the inputs line is the
#     same. The inputs are every file generate-agents.sh --print-tier-map
#     --check --quick reads: the project's .ia-engineering/tier-map, the
#     framework's and the project's rosters, .claude/agents/ and each agent in
#     it, the generator itself, and this hook. The inputs line holds which of
#     them exist, the framework root, whether cygpath is there (the quick
#     check spells the root with it), and, in an adopting project, the
#     framework's top level and commit, read by the same git command the
#     quick check runs (#471). A file created, removed, renamed into
#     .claude/agents/ or edited, a framework upgrade, or a moved project
#     therefore sends the event to the generator.
#
# The file's time is set to one second before the run started, not when it
# was written, so an input changed while the generator ran is newer than it.
# An input changed in the second or two before a run is newer too: the next
# clear runs the generator once more, and keeps its block again.
# A full run whose block is already kept, unchanged and still valid, writes
# nothing. Only a verdict is kept: a map line from a generator that exited 0
# or 1, and the quick check's count of agents. A run that gave no verdict (the
# tier map refused, the agents not checked, a generator that could not start)
# keeps nothing and removes the kept block, so the next clear or compact asks
# the generator again rather than replaying a failure or an older block (PR
# #520, CR F1). Anything that fails here (no cache directory, no GNU touch -d,
# a file or directory another user could write) leaves the event to the
# generator, never to an older block.
SS_KEPT=""
SS_KEPT_HEAD="iaeng session-start kept v1"
SS_KEPT_END="end"$'\t'"iaeng session-start kept"
if [ -n "$IA_CACHE" ] && [ -n "$SS_KEY" ]; then
  SS_KEPT="$IA_CACHE/ss-${SS_KEY//[^A-Za-z0-9._-]/_}"
  a_flat "$SS_KEY"; SS_KEY_FLAT="$A_FLAT"
fi

# ss_kept_inputs — SS_FP: the inputs line; SS_IN: every input that exists,
# each compared with the kept file by -nt.
ss_kept_inputs() {
  local f c=0 top="" sha="" g=""
  SS_IN=()
  SS_FP="root=$ROOT"
  for f in "$BASE/.ia-engineering/tier-map" "$BASE/.ia-engineering/Registry/employees.yml" \
           "$ROOT/Registry/employees.yml" "$GEN" "$HOOKS_DIR/session-start.sh" "$BASE/.claude/agents"; do
    if [ -e "$f" ]; then SS_FP="$SS_FP 1"; SS_IN+=("$f"); else SS_FP="$SS_FP 0"; fi
  done
  for f in "$BASE"/.claude/agents/*.md; do
    [ -e "$f" ] && SS_IN+=("$f")
  done
  command -v cygpath >/dev/null 2>&1 && c=1
  SS_FP="$SS_FP cygpath=$c"
  if ! [ "$ROOT" -ef "$BASE" ]; then
    g="$(git -C "$ROOT" rev-parse --show-toplevel HEAD 2>/dev/null)"
    top="${g%%$'\n'*}"
    case "$g" in *$'\n'*) sha="${g#*$'\n'}" ;; esac
    SS_FP="$SS_FP commit=$top $sha"
  fi
  a_flat "$SS_FP"; SS_FP="$A_FLAT"
  return 0
}

# ss_kept_valid — true when the kept file is this project's, whole, with this
# inputs line, and no input is newer; SS_KEPT_BLOCK is then its block. Who
# could write it is checked by the caller that prints it.
ss_kept_valid() {
  local f k="" hdr
  SS_KEPT_BLOCK=""
  # Defence in depth: a link is already refused by iaeng_untrusted before a
  # clear reads the file and by ss_kept_write before a run writes it, so no
  # test can see this ! -L alone (PR #520, CR N1). Kept so that this
  # function never reads through a link whoever calls it.
  [ -n "$SS_KEPT" ] && [ -f "$SS_KEPT" ] && [ ! -L "$SS_KEPT" ] || return 1
  for f in ${SS_IN[@]+"${SS_IN[@]}"}; do
    [ "$f" -nt "$SS_KEPT" ] && return 1
  done
  IFS= read -r -d '' -n 65536 k < "$SS_KEPT" 2>/dev/null
  hdr="$SS_KEPT_HEAD"$'\n'"project"$'\t'"$SS_KEY_FLAT"$'\n'"inputs"$'\t'"$SS_FP"$'\n'
  case "$k" in
    "$hdr"*$'\n'"$SS_KEPT_END"$'\n') ;;
    *) return 1 ;;
  esac
  k="${k#"$hdr"}"
  SS_KEPT_BLOCK="${k%"$SS_KEPT_END"$'\n'}"
  return 0
}

# ss_kept_write <block> <start> — keeps the block, its time set to one
# second before <start>, through a new file renamed into place, never
# through a link, only into a cache directory the user alone can write, made
# 0700 here when nothing made it yet (as the drift check makes it). That
# directory test is the only one: iaeng_cache_dir checks where the directory
# is, not who can write it.
ss_kept_write() {
  local tmp
  [ -n "$SS_KEPT" ] && [ ! -L "$SS_KEPT" ] || return 0
  case "$1" in *$'\n') ;; *) return 0 ;; esac
  if [ ! -d "$IA_CACHE" ]; then
    mkdir -p "${IA_CACHE%/*}" 2>/dev/null
    mkdir -m 700 "$IA_CACHE" 2>/dev/null
  fi
  [ -d "$IA_CACHE" ] && ! iaeng_untrusted "$IA_CACHE" || return 0
  tmp="$SS_KEPT.$$.tmp"
  { (umask 077; printf '%s\n%s\t%s\n%s\t%s\n%s%s\n' "$SS_KEPT_HEAD" project "$SS_KEY_FLAT" inputs "$SS_FP" "$1" "$SS_KEPT_END" > "$tmp") \
      && touch -d "@$(($2 - 1))" "$tmp" && mv -f "$tmp" "$SS_KEPT"; } 2>/dev/null
  [ -e "$tmp" ] && rm -f "$tmp" 2>/dev/null
  return 0
}

# ss_tier_block — the tier map in force and the agents check, printed.
# SS_VERDICT is 1 only when both gave a verdict: the map, and the quick
# check's count of agents. Only such a block is kept.
ss_tier_block() {
  SS_VERDICT=0
  # Claude Code watches only the agents directories that existed when the
  # session started: one created later is loaded by the next session. Read
  # before anything can create it.
  A_DIR_AT_START=0
  [ -d "$BASE/.claude/agents" ] && A_DIR_AT_START=1
  TIER_OUT="$(CDPATH='' cd -- "$BASE" 2>&1 && bash "$GEN" --target claude-code --project . --print-tier-map --check --quick --format tsv 2>&1)"
  TIER_RC=$?
  # One pass over the output, in the shell: no process per line read. The
  # map lines, the quick check's records, its summary and its command.
  TIER_MAP=""; TIER_SRC=""; TIER_EFFORT=""
  A_SUM=""; A_CMD=""; A_WHY=""; A_MISS=(); A_STALE=(); A_OLD=(); A_NOREAD=(); A_CLASH=()
  while IFS= read -r t_l; do
    case "$t_l" in
      map=*) [ -n "$TIER_MAP" ] || TIER_MAP="$t_l" ;;
      effort-map=*) [ -n "$TIER_EFFORT" ] || TIER_EFFORT="$t_l" ;;
      '# mapping: '*) [ -n "$TIER_SRC" ] || TIER_SRC="${t_l#'# mapping: '}" ;;
      '# generate-agents.sh --check --quick: '*) A_SUM="$t_l" ;;
      '# regenerate: '*) [ -n "$A_CMD" ] || A_CMD="${t_l#'# regenerate: '}" ;;
      agent$'\t'*)
        # agent TAB status TAB path TAB detail. Only the file's name is
        # shown: the generator writes <slug>.md, the slug made of a-z, 0-9
        # and - alone, and flattens every field. No other text of a record,
        # the root an agent names included, reaches the session. The detail
        # only sorts a stale agent: its framework commit is not the one in
        # use (#471), git gives no commit for this framework (no upgrade is
        # needed for that: a copied framework, or a checkout git refuses to
        # read), or its framework root is not this framework. Another file
        # of the directory may also carry its name: (#527): said apart, as a
        # generation does not change it, alone or after another reason.
        a_r="${t_l#agent$'\t'}"; a_s="${a_r%%$'\t'*}"; a_r="${a_r#*$'\t'}"
        a_p="${a_r%%$'\t'*}"; a_d=""
        case "$a_r" in *$'\t'*) a_d="${a_r#*$'\t'}" ;; esac
        a_p="${a_p##*/}"; a_p="${a_p%.md}"
        case "$a_s:$a_d" in
          missing:*) A_MISS+=("$a_p") ;;
          'stale:another agent in its directory carries its name: '*) ;;
          'stale:it was generated from framework commit '*', and git gives no commit for this framework'*) A_NOREAD+=("$a_p") ;;
          'stale:it was generated from framework commit '*|'stale:it records no framework commit'*) A_OLD+=("$a_p") ;;
          stale:*) A_STALE+=("$a_p") ;;
        esac
        case "$a_d" in
          'another agent in its directory carries its name: '*|*'; also, another agent in its directory carries its name: '*) A_CLASH+=("$a_p") ;;
        esac ;;
      *) [ -n "$A_WHY" ] || A_WHY="$t_l" ;;
    esac
  done <<< "$TIER_OUT"
  # 0 or 1 is the quick check's verdict; the map is printed either way. Any
  # other exit, or no map line, is a refusal.
  if [ "$TIER_RC" -le 1 ] && [ -n "$TIER_MAP" ]; then
    # tier_of <tier> — TIER_VAL: the value after the last "=<tier>=" or
    # ",<tier>=" of the map, up to the next comma, as the sed it replaces
    # read it (greedy .*), in the shell: no process (WU-IAENG-452).
    tier_of() {
      TIER_VAL=""
      case "$TIER_MAP" in
        *[=,]"$1"=*) TIER_VAL="${TIER_MAP##*[=,]"$1"=}"; TIER_VAL="${TIER_VAL%%,*}" ;;
      esac
    }
    tier_of strategic; T_STRATEGIC="$TIER_VAL"
    tier_of standard; T_STANDARD="$TIER_VAL"
    tier_of lightweight; T_LIGHTWEIGHT="$TIER_VAL"
    echo "Tier map in force — mapping: $TIER_SRC"
    echo "  $TIER_MAP"
    echo "  $TIER_EFFORT"
    echo "  A Tier Override (Core/CAPABILITY_TIERS.md) runs the Work Unit on the model this map gives the target tier — never on a model or alias of the Main Agent's own choosing. When that model is the one the Employee's generated agent already pins, dispatch with no model parameter; otherwise pass exactly that value, and if the dispatch cannot take it, stop and ask the Director rather than substitute one (Adapters/ai-runtimes/README.md, How a per-Work-Unit Execution tier is actually run)."
    if [ -n "$T_LIGHTWEIGHT" ] && [ "$T_LIGHTWEIGHT" = "$T_STANDARD" ] && [ "$T_LIGHTWEIGHT" = "$T_STRATEGIC" ]; then
      echo "  Here Strategic Judgment, Standard Execution and Lightweight Execution all map to $T_LIGHTWEIGHT: an override between them changes no model — dispatch without a model parameter."
    fi
  else
    echo "WARNING: the tier map could not be resolved — ${TIER_OUT%%$'\n'*}"
    echo "  Fix .ia-engineering/tier-map (Adapters/ai-runtimes/README.md). Until then a Tier Override has no model to use: ask the Director rather than pick one."
  fi
  echo

  # --- The Employees' agents, present and naming this framework (WU-IAENG-434)
  # .claude/agents/ is per clone, gitignored and never committed, so a fresh
  # clone or a second machine has none, and since WU-IAENG-430 an adopting
  # project's agents name the absolute framework root of the clone that
  # generated them. Session start checks each agent's framework root is the
  # project's framework, by identity (generate-agents.sh --check --quick),
  # never because that directory exists: a moved project or a copied clone
  # would otherwise send every Employee to read the Standards somewhere else.
  # Said at every session until they are regenerated, with the command that
  # regenerates them, as the generator prints it. Nothing when every agent is
  # present and names this framework. Their content is compared by
  # check-framework-drift.sh without --quick, which costs a generation. When
  # the tier map was refused, the generator stopped before this check, and the
  # warning above says what to fix first.
  #
  # An upgrade that changes only Employees/ left every agent naming this root,
  # so nothing was said while each Employee followed its old definition
  # (#471). Each agent of an adopting project now records the framework
  # commit it was generated from, and the quick check compares it with the
  # commit in use: one that differs, or that an agent does not record, is
  # stale too, detected with no command to type (Director decision, 18
  # November 2026). An agent recording a commit while git gives none for
  # this framework has its own clause: no upgrade need be the cause.
  if [ "$TIER_RC" -le 1 ] && [ -n "$TIER_MAP" ]; then
    a_flat "$GEN"; a_sq "$A_FLAT"; A_GEN="$A_SQ"
    A_N="${A_SUM#*to act on. }"; A_N="${A_N%% agent(s)*}"
    case "$A_N" in ''|*[!0-9]*) A_N="" ;; esac
    [ -n "$A_N" ] && SS_VERDICT=1
    # Every case where an Employee cannot be dispatched by name ends on the
    # same rule: no generic agent in its place (Core/MAIN_AGENT_CONDUCT.md,
    # Dispatch Discipline), and a failure goes to the Director.
    A_RULE_ONE="Until a named Employee can be dispatched, dispatch none, and never a generic agent in its place (Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline)."
    A_RULE="$A_RULE_ONE If the command fails, stop and report it to the Director."
    if [ -z "$A_N" ]; then
      # No verdict is never silence: the check did not run to its end.
      a_flat "$A_WHY"; A_WHY="$A_FLAT"
      [ "${#A_WHY}" -gt 160 ] && A_WHY="${A_WHY:0:160}..."
      echo "IA Engineering agents: not checked (${A_WHY:-the check gave no result}). Until the check passes, dispatch no Employee, and never a generic agent in its place, and report the cause to the Director. Check them by hand: bash $A_GEN --check --quick"
      echo
    elif [ "${#A_MISS[@]}" -gt 0 ] || [ "${#A_STALE[@]}" -gt 0 ] || [ "${#A_OLD[@]}" -gt 0 ] || [ "${#A_NOREAD[@]}" -gt 0 ] || [ "${#A_CLASH[@]}" -gt 0 ]; then
      # a_list <items...> — "a, b, c and 2 more".
      a_list() {
        local out="" i=0 x
        for x in "$@"; do
          i=$((i + 1))
          [ "$i" -le 3 ] && out="${out:+$out, }$x"
        done
        [ "$i" -gt 3 ] && out="$out and $((i - 3)) more"
        printf '%s' "$out"
      }
      A_TXT=""
      if [ "${#A_MISS[@]}" -gt 0 ]; then
        A_TXT="${#A_MISS[@]} of $A_N roster Employees have no agent in .claude/agents/ ($(a_list "${A_MISS[@]}"))"
      fi
      if [ "${#A_STALE[@]}" -gt 0 ]; then
        A_TXT="${A_TXT:+$A_TXT; }${#A_STALE[@]} of $A_N agents are stale ($(a_list "${A_STALE[@]}")): the framework root each one names is not this project's framework, so its Employee would read the framework somewhere else. The project moved, or they were generated in another clone or before agents named a root"
      fi
      if [ "${#A_OLD[@]}" -gt 0 ]; then
        A_TXT="${A_TXT:+$A_TXT; }${#A_OLD[@]} of $A_N agents are stale ($(a_list "${A_OLD[@]}")): they were not generated from the framework commit in use, but before an upgrade or before agents recorded their commit, so each Employee may follow a definition the upgrade changed"
      fi
      if [ "${#A_NOREAD[@]}" -gt 0 ]; then
        a_cmd "$ROOT"
        A_TXT="${A_TXT:+$A_TXT; }${#A_NOREAD[@]} of $A_N agents are stale ($(a_list "${A_NOREAD[@]}")): each records a framework commit, but git gives none for this framework: it was copied in rather than checked out, or git refuses to read its checkout (git -C $A_CMD_WORD rev-parse --show-toplevel says which)"
      fi
      # Another file of .claude/agents/ carrying an Employee's name: (#527).
      # Only the Employee's name is shown, as for every record: bash $A_GEN
      # --check --quick names the other file.
      if [ "${#A_CLASH[@]}" -gt 0 ]; then
        A_TXT="${A_TXT:+$A_TXT; }${#A_CLASH[@]} of $A_N agents share their name with another agent in .claude/agents/ ($(a_list "${A_CLASH[@]}")): a dispatch to that name may reach the other agent, as the runtime chooses. Give the other agent another name, the name: in its frontmatter (bash $A_GEN --check --quick names its file); a generation does not change it"
      fi
      # A name clash alone has no command to run: the rule alone follows.
      if [ "${#A_MISS[@]}" -eq 0 ] && [ "${#A_STALE[@]}" -eq 0 ] && [ "${#A_OLD[@]}" -eq 0 ] && [ "${#A_NOREAD[@]}" -eq 0 ]; then
        echo "IA Engineering agents: $A_TXT."
        echo "  $A_RULE_ONE"
        echo
        return 0
      fi
      a_flat "$A_CMD"; A_CMD="$A_FLAT"
      echo "IA Engineering agents: $A_TXT. Agents are generated in each clone and never committed. Regenerate them before dispatching any Employee: ${A_CMD:-bash $A_GEN}"
      # A stale agent may mean a moved project, whose core.hooksPath still
      # names the old path, so no git hook runs until install.sh rewrites it
      # (QA-467-02, #470): said in one sentence, with the path from the
      # project root, quoted only when it needs it. Not for an agent that is
      # stale by its commit alone: its root is this framework.
      A_MOVED=""
      if [ "${#A_STALE[@]}" -gt 0 ]; then
        a_cmd "$ROOT/Adapters/scripts/install.sh"
        A_MOVED="If the project moved, also re-run $A_CMD_WORD: core.hooksPath still names the old path, so no git hook runs. "
      fi
      # The restart clause only when the directory did not exist at session
      # start: a file added to a directory that did is loaded within seconds.
      if [ "$A_DIR_AT_START" -eq 0 ]; then
        echo "  .claude/agents/ did not exist when this session started, so Claude Code loads the agents only in a new session: run the command, then ask the Director to restart the session. $A_MOVED$A_RULE"
      else
        echo "  $A_MOVED$A_RULE"
      fi
      echo
    fi
  fi
  return 0
}

if [ -n "$GEN" ] && [ -f "$GEN" ]; then
  SS_DONE=0
  SS_KEPT_UNTRUSTED=0
  [ -n "$SS_KEPT" ] && ss_kept_inputs
  # clear and compact: the kept block, when only the user could have written
  # it, checked before it is read, and it is valid. One that someone else
  # could have written is not read, and is replaced below, so that a full run
  # finding it valid and unchanged does not leave it in place for good.
  if [ "$SS_LIGHT" -eq 1 ] && [ -n "$SS_KEPT" ] && [ -f "$SS_KEPT" ]; then
    if iaeng_untrusted "$IA_CACHE" "$SS_KEPT"; then
      SS_KEPT_UNTRUSTED=1
    elif ss_kept_valid; then
      printf '%s' "$SS_KEPT_BLOCK"
      SS_DONE=1
    fi
  fi
  if [ "$SS_DONE" -eq 0 ]; then
    SS_T0=""
    iaeng_now_to SS_T0
    # The block's own trailing empty line survives the substitution: the
    # verdict (0 or 1) and an x follow it, and are cut off.
    SS_VERDICT=0
    SS_BLOCK="$(ss_tier_block; printf '%sx' "$SS_VERDICT")"
    SS_VERDICT="${SS_BLOCK: -2:1}"
    SS_BLOCK="${SS_BLOCK%??}"
    printf '%s' "$SS_BLOCK"
    if [ -z "$SS_KEPT" ]; then
      :
    elif [ "$SS_VERDICT" != 1 ]; then
      # No verdict: nothing kept, and no older block left to replay. A link
      # is removed, never followed.
      if [ -e "$SS_KEPT" ] || [ -L "$SS_KEPT" ]; then
        rm -f "$SS_KEPT" 2>/dev/null
      fi
    elif [ -n "$SS_T0" ] \
       && { [ "$SS_KEPT_UNTRUSTED" -eq 1 ] || ! { ss_kept_valid && [ "$SS_KEPT_BLOCK" = "$SS_BLOCK" ]; }; }; then
      ss_kept_write "$SS_BLOCK" "$SS_T0"
    fi
  fi
fi

# The repository state: read on every event, the work the session left is
# what /clear and compaction need back (#304, AC2). Its first 15 lines, cut in
# the shell where head and sed cut them; git status ran above, with the
# work-tree test.
if [ "$GIT_WT" -eq 1 ]; then
  echo "Repository state now:"
  if [ -n "$GS_OUT" ]; then
    g_i=0
    while IFS= read -r g_l && [ "$g_i" -lt 15 ]; do
      printf '  %s\n' "$g_l"; g_i=$((g_i + 1))
    done <<< "$GS_OUT"
  fi
  echo
fi

# --- Framework drift, at a glance (WU-IAENG-359) ----------------------------
# The Director's requirement (21 Oct 2026): checks run on their own in the
# flow of the session, never behind a flag a person must remember, and say
# nothing when everything is current. DEF-IAENG-REL014-01 is the case: an
# adopter one upgrade behind failed a required check and nothing told it.
#
# check-framework-drift.sh --quick (A version, B files by plain diff, D hook
# command paths) is read as tsv, and at most three lines are printed, one per
# family, only for what is actionable, each naming the command that explains
# it, then one "N accepted" line when the project recorded reviewed edits as
# accepted (WU-IAENG-456, issue #420), all of it read in the shell: no
# process. Its result is kept in a user-level cache, so an unchanged project costs
# a stat (the script's header, --QUICK). Never in the framework repository,
# which validate-framework.sh covers. Bounded: TERM at 2.8 s, KILL 0.2 s later;
# `timeout` ends the whole process group, so no process of that run outlives
# the hook. A fault or an incomplete check is said ONCE (remembered beside the
# cache) and then not again until it changes or a run completes. Nothing here
# can fail the session.
#
# An overrun (WU-IAENG-418, issue #366). Under Git for Windows a cold --quick
# took 4.9 to 5.6 s in the 28 Oct rehearsal, and on a machine busy with other
# agents every process launch costs seconds, so even a cache hit can take
# 20 s: no run cut at 2.8 s ever kept anything, and every later session was
# cut too, in silence. Now the cut run is started again, detached from the
# hook's output and bounded at 300 s. It keeps its result in the cache, and
# beside the cache it leaves the next session two files, each beginning with
# a "project TAB <path>" line: bg-<project>, then "started <pid>" and later
# "done <exit>"; and bg-<project>.tsv, then its output.
# A session whose own run is cut again reports from that output, read and
# capped exactly as a run's (and said to come from an earlier run), so a
# verdict reaches the session even when no run fits the budget. A run still
# going is said once; a run that ended with no result is said at EVERY session
# until one completes: no result is never silence (Adapters/README.md, the
# Check Convention, rule 1). The command these lines name keeps its result in
# the same cache by hand. Declared limit: the result reported after an
# overrun is the earlier run's, so a change made since shows one session late.
#
# Not on clear or compact (WU-IAENG-452): neither changes the framework's
# installation, which is what this reads, and the session's startup or resume
# already ran it.
DRIFT_SH="${ROOT:+$ROOT/Adapters/scripts/check-framework-drift.sh}"
if [ "$SS_LIGHT" -eq 0 ] && [ -n "$DRIFT_SH" ] && [ -f "$DRIFT_SH" ] && ! [ "$ROOT" -ef "$BASE" ]; then
  DRIFT_SHOWN="$ROOT"
  case "$ROOT" in "$BASE"/*) DRIFT_SHOWN="${ROOT#"$BASE"/}" ;; esac
  DRIFT_SHOWN="${DRIFT_SHOWN#./}"
  # Quoted only when it needs it, so a framework outside the project, or
  # imported under a name with a space, runs as printed too (issue #417).
  a_word "$DRIFT_SHOWN/Adapters/scripts/check-framework-drift.sh"
  DRIFT_RUN="bash $A_WORD"
  # The cache directory resolved above (IA_CACHE). The script applies the
  # same rule again, and trusts the directory only when the user alone can
  # write it (SEC-IAENG-359-01, -03).
  DRIFT_CACHE="$IA_CACHE"
  DRIFT_KEY="$SS_KEY"
  DRIFT_SAID="${DRIFT_CACHE:+$DRIFT_CACHE/said-${DRIFT_KEY//[^A-Za-z0-9._-]/_}}"
  DRIFT_BG="${DRIFT_CACHE:+$DRIFT_CACHE/bg-${DRIFT_KEY//[^A-Za-z0-9._-]/_}}"
  DRIFT_BGV="${DRIFT_BG:+$DRIFT_BG.tsv}"
  # The command that runs the check as the hook does and keeps its result in
  # the cache the next session reads: what an overrun line tells a person to
  # run. Without a cache there is nothing to keep: the full check instead.
  DRIFT_FILL="$DRIFT_RUN"
  if [ -n "$DRIFT_CACHE" ]; then
    printf -v d_q '%q' "$DRIFT_CACHE"
    DRIFT_FILL="$DRIFT_RUN --quick --cache-dir $d_q"
  fi

  # drift_once <line> — prints it unless it is the line said last time. The
  # memory is read only when the user alone could have written it, and
  # written through a new file renamed into place: never through a link.
  drift_once() {
    local prev=""
    if [ -n "$DRIFT_SAID" ] && [ -f "$DRIFT_SAID" ] \
       && ! iaeng_untrusted "$DRIFT_CACHE" "$DRIFT_SAID"; then
      IFS= read -r prev < "$DRIFT_SAID" || true
    fi
    [ "$prev" = "$1" ] && return 0
    printf '%s\n\n' "$1"
    [ -n "$DRIFT_SAID" ] && [ ! -L "$DRIFT_SAID" ] || return 0
    if [ ! -d "$DRIFT_CACHE" ]; then
      mkdir -p "${DRIFT_CACHE%/*}" 2>/dev/null
      mkdir -m 700 "$DRIFT_CACHE" 2>/dev/null
    fi
    if [ -d "$DRIFT_CACHE" ] && ! iaeng_untrusted "$DRIFT_CACHE"; then
      { (umask 077; printf '%s\n' "$1" > "$DRIFT_SAID.$$.tmp") \
          && mv -f "$DRIFT_SAID.$$.tmp" "$DRIFT_SAID"; } 2>/dev/null
      [ -e "$DRIFT_SAID.$$.tmp" ] && rm -f "$DRIFT_SAID.$$.tmp" 2>/dev/null
      # The said-once memory and background-run files of projects gone or
      # quiet for 30 days are removed here, where a line is written, so a
      # session that says nothing starts no process for it: they piled up
      # from every rehearsal (issue #367). Regular files only (-type f is
      # false for a link), named as this hook names them, at the top of a
      # cache directory the user alone can write. A project still drifting
      # after 30 days hears its line once more. The kept tier map and agents
      # block (ss-*) goes the same way: a project whose block was not
      # rewritten for 30 days runs its generator again on its next /clear.
      find "$DRIFT_CACHE" -maxdepth 1 -type f \( -name 'said-*' -o -name 'bg-*' -o -name 'ss-*' \) \
        -mtime +30 -exec rm -f {} + 2>/dev/null
    fi
    return 0
  }
  # d_cap <text> — D_CAPPED: the text cut at 160 bytes. Every free-text
  # field printed here was read from the check or its cache, and becomes the
  # session's context: none can carry more than that (SEC-IAENG-359-01).
  d_cap() {
    D_CAPPED="$1"
    [ "${#D_CAPPED}" -gt 160 ] && D_CAPPED="${D_CAPPED:0:160}..."
    return 0
  }

  # The background run's two files begin with the project they are about:
  # their names are the path with every other character made "_", so two
  # projects can share them ("/w/a/b" and "/w/a_b"), and a file about another
  # project is not this one's (as the script's cache_replay checks its own).
  D_BGHEAD="project"$'\t'"$DRIFT_KEY"

  # d_bg_load — what the background run of an earlier session left, read
  # only when the user alone could have written it and it is about this
  # project. Called only where DRIFT_BG is set. DRIFT_BGS is "" (nothing
  # readable as this hook's own), running, ended (stopped from outside: gone
  # with no report, or started more than 6 minutes ago, past its own 300 s
  # bound, so a reused pid cannot keep it "running"), done, or failed <exit>.
  # The status line is matched whole, so no text of it reaches the session.
  # D_BGV is 1 when that run's output is in DRIFT_OUT, at most 400 lines, for
  # d_result to read as it reads a run's. It is a file, so it is read as
  # data: every control character but the TAB that separates fields becomes
  # a space again, the C1 pairs as the script flattens them
  # (SEC-IAENG-357-01, -358-01).
  d_bg_load() {
    local l="" p="" n=0 c1=$'\xc2' LC_ALL=C
    local -a fs=()
    DRIFT_BGS=""; D_BGV=0; DRIFT_OUT=""
    [ -f "$DRIFT_BG" ] && fs+=("$DRIFT_BG")
    [ -f "$DRIFT_BGV" ] && fs+=("$DRIFT_BGV")
    [ "${#fs[@]}" -gt 0 ] || return 0
    iaeng_untrusted "$DRIFT_CACHE" "${fs[@]}" && return 0
    if [ -f "$DRIFT_BG" ]; then
      { IFS= read -r p; IFS= read -r l; } < "$DRIFT_BG"
      if [ "$p" = "$D_BGHEAD" ]; then
        if [[ "$l" =~ ^started\ ([0-9]{1,10})$ ]]; then
          # DRIFT_BG is absolute (DRIFT_CACHE is canonical): never an option.
          if kill -0 "${BASH_REMATCH[1]}" 2>/dev/null \
             && [ -z "$(find "$DRIFT_BG" -mmin +6 2>/dev/null)" ]; then
            DRIFT_BGS=running
          else
            DRIFT_BGS=ended
          fi
        elif [[ "$l" =~ ^done\ ([0-9]{1,3})$ ]]; then
          if [ "${BASH_REMATCH[1]}" = 0 ]; then DRIFT_BGS="done"; else DRIFT_BGS="failed ${BASH_REMATCH[1]}"; fi
        fi
      fi
    fi
    if [ -f "$DRIFT_BGV" ]; then
      {
        IFS= read -r p
        if [ "$p" = "$D_BGHEAD" ]; then
          while [ "$n" -lt 400 ] && IFS= read -r l; do
            l="${l//[$'\x01'-$'\x08'$'\x0b'-$'\x1f'$'\x7f']/ }"
            l="${l//"$c1"[$'\x80'-$'\x9f']/ }"
            DRIFT_OUT="$DRIFT_OUT$l"$'\n'; n=$((n + 1))
          done
          D_BGV=1
        fi
      } < "$DRIFT_BGV"
    fi
    return 0
  }
  # d_bg_write <file> <text> — the project line, then the text, through a new
  # file renamed into place, never through a link, only into a cache
  # directory the user alone owns, made 0700 here when no run made it yet
  # (as drift_once makes it).
  d_bg_write() {
    [ -n "$1" ] && [ -n "$DRIFT_CACHE" ] && [ ! -L "$1" ] || return 0
    if [ ! -d "$DRIFT_CACHE" ]; then
      mkdir -p "${DRIFT_CACHE%/*}" 2>/dev/null
      mkdir -m 700 "$DRIFT_CACHE" 2>/dev/null
    fi
    [ -d "$DRIFT_CACHE" ] && ! iaeng_untrusted "$DRIFT_CACHE" || return 0
    { (umask 077; printf '%s\n%s\n' "$D_BGHEAD" "$2" > "$1.$$.tmp") && mv -f "$1.$$.tmp" "$1"; } 2>/dev/null
    [ -e "$1.$$.tmp" ] && rm -f "$1.$$.tmp" 2>/dev/null
    return 0
  }
  # d_bg_start — the check again, exactly as the hook runs it, bounded at
  # 300 s and detached: every descriptor goes to /dev/null, so Claude Code,
  # which waits for the hook's output to close, does not wait for it. The
  # script keeps its result in the cache itself (--cache-dir); this subshell
  # keeps the output of a run that exited 0 for the next session, then its
  # exit status. Called only where DRIFT_BG is set. $BASHPID is bash 4: on
  # bash 3.2 "started " is written, which d_bg_load reads as nothing, so a
  # second run may start; never a fault.
  d_bg_start() {
    (
      d_bg_write "$DRIFT_BG" "started ${BASHPID:-}"
      out="$(CDPATH='' cd -- "$BASE" 2>/dev/null && "$DRIFT_TO" -k 1 300 bash "$DRIFT_SH" "${DRIFT_ARGS[@]}" </dev/null 2>/dev/null)"
      rc=$?
      [ "$rc" -eq 0 ] && d_bg_write "$DRIFT_BGV" "$out"
      d_bg_write "$DRIFT_BG" "done $rc"
    ) </dev/null >/dev/null 2>&1 &
    return 0
  }

  # d_list <max> <items...> — D_LIST: "a, b, c and 2 more"; a name read from
  # the project is cut at 160 bytes (d_cap), so no line floods the context.
  # Set by name, so a caller starts no subshell for it (WU-IAENG-456).
  d_list() {
    local max="$1" out="" i=0 x; shift
    for x in "$@"; do
      i=$((i + 1))
      d_cap "$x"
      [ "$i" -le "$max" ] && out="${out:+$out, }$D_CAPPED"
    done
    [ "$i" -gt "$max" ] && out="$out and $((i - max)) more"
    D_LIST="$out"
    return 0
  }
  # d_broken — one broken path (family D) of d_result's record into D_BRK:
  # the path and why, each cut at 160 bytes, then the outcome that applies,
  # in this hook's own words (issue #415). It said "so that guard is
  # silently off" of every one, while a guard whose entry has "onFailure":
  # "block" refuses every call it guards. check-framework-drift.sh writes a
  # hook command's record as "<why>; <outcome>; named by ...", the outcome
  # taken from the entry's "onFailure" and its event, and core.hooksPath's
  # as "<why>: ...". The record's outcome is matched, never printed. One in
  # another form (a background run of an older framework, a tampered cache)
  # gets the wording that is true of both outcomes.
  #
  # On another event, the record names the event in parentheses. A name of
  # letters alone is matched against a fixed list, what exit code 2 does on
  # it (Claude Code hooks reference, "Exit code 2 behavior per event" and
  # "Block the action when a hook fails", read 24 November 2026), and only
  # those words are printed; another name of letters alone is named as it
  # stands. A PreToolUse guard that refuses every call may refuse the drift
  # line's own command too: D_REFUSES is set, and the line then sends that
  # command to the Director, in a terminal, with TROUBLESHOOTING entry C.
  D_RE_EVENT='^its entry has "onFailure": "block", so a failure does what exit code 2 does on its event \(([A-Za-z]{1,40})\)'
  d_broken() {
    local why="${d_r%%;*}" rest="" out ev
    case "$d_r" in *'; '*) rest="${d_r#*; }" ;; esac
    case "$d_r" in
      'core.hooksPath is relative:'*)
        out="core.hooksPath is relative, so a linked git worktree runs no git hook" ;;
      'core.hooksPath names a directory that does not exist:'*)
        out="core.hooksPath names a directory that does not exist, so git runs no git hook" ;;
      *)
        d_cap "${why%%:*}"; out="$D_CAPPED"
        case "$rest" in
          'its entry has "onFailure": "block", so Claude Code refuses every call it guards'*)
            D_REFUSES=1
            out="$out; its entry has \"onFailure\": \"block\", so Claude Code refuses every call it guards" ;;
          'its entry has "onFailure": "block", so a failure does what exit code 2 does on its event'*)
            ev=""
            [[ "$rest" =~ $D_RE_EVENT ]] && ev="${BASH_REMATCH[1]}"
            case "$ev" in
              UserPromptSubmit) ev="so Claude Code blocks every prompt (UserPromptSubmit)" ;;
              PermissionRequest) ev="so Claude Code denies every permission request it handles (PermissionRequest)" ;;
              UserPromptExpansion) ev="so Claude Code blocks every prompt expansion it handles (UserPromptExpansion)" ;;
              PostToolBatch) ev="so Claude Code stops the agentic loop after every tool batch it handles (PostToolBatch)" ;;
              TaskCreated) ev="so Claude Code rolls back every task creation it handles (TaskCreated)" ;;
              ConfigChange) ev="so Claude Code blocks every configuration change it handles (ConfigChange)" ;;
              PreCompact) ev="so Claude Code blocks every compaction it handles (PreCompact)" ;;
              PreModelSwitch) ev="so Claude Code blocks every model switch it handles (PreModelSwitch)" ;;
              Elicitation|ElicitationResult) ev="so Claude Code declines every elicitation it handles ($ev)" ;;
              WorktreeCreate) ev="so every worktree creation it handles fails (WorktreeCreate)" ;;
              WorktreeRemove) ev="so every worktree removal it handles fails (WorktreeRemove)" ;;
              PostToolUse|PostToolUseFailure|PermissionDenied|Notification|SubagentStart|SessionStart|Setup|SessionEnd|CwdChanged|DirectoryAdded|FileChanged|PostCompact|PostModelSwitch|StopFailure|InstructionsLoaded|MessageDisplay)
                ev="which blocks nothing on $ev, so its check is off" ;;
              '') ev="so a failure does what exit code 2 does on its event" ;;
              *) ev="so a failure does what exit code 2 does on $ev" ;;
            esac
            out="$out; its entry has \"onFailure\": \"block\", $ev" ;;
          'the hook fails, so its check is silently off'*)
            out="$out; the hook fails, so its check is silently off" ;;
          *)
            out="$out; the hook fails: its check is off, or, for an entry with \"onFailure\": \"block\", every call it guards is refused" ;;
        esac ;;
    esac
    d_cap "$d_p"
    D_BRK+=("$D_CAPPED ($out)")
  }
  # d_result — reads DRIFT_OUT, the tsv output of a run that exited 0, into
  # DRIFT_LINES (one line per family, each begun with D_HEAD) or DRIFT_ONCE,
  # and D_ACCLINE, the one "N accepted" line (WU-IAENG-456, issue #420): a
  # reviewed edit the project recorded in .ia-engineering/drift-accepted.tsv
  # is not to act on while neither file changes, and is said in that line
  # instead of the line to act on. One whose acceptance lapsed is to act on
  # again, and named so. Every field arrives flattened: the script turns each
  # control character into a space (SEC-IAENG-357-01).
  d_result() {
    D_VER=""; D_ABS=(); D_DIF=(); D_BRK=(); D_ACC=(); D_FILES=0; D_INDET=""; D_ACT=""; D_SUM=0; D_REFUSES=0
    # The version line is built from fixed words, the tag and the count
    # alone: no text of the record (or of a cache) reaches it.
    D_RE_BEHIND='^last tag known locally: ([A-Za-z0-9._/+-]{1,64}), ([0-9]{1,4}) tag\(s\) behind'
    while IFS=$'\t' read -r d_f d_s d_p d_r; do
      case "$d_f" in
        '# check-framework-drift:'*)
          D_SUM=1
          D_ACT="${d_f#'# check-framework-drift: '}"; D_ACT="${D_ACT%% to act on*}"
          case "$D_ACT" in ''|*[!0-9]*) D_ACT="" ;; esac ;;
        ''|'#'*) ;;
        *)
          [ "$d_f" = file ] && D_FILES=$((D_FILES + 1))
          case "$d_f:$d_s" in
            version:behind)
              if [[ "$d_r" =~ $D_RE_BEHIND ]]; then
                D_VER="${D_VER:+$D_VER; }last tag known locally: ${BASH_REMATCH[1]}, ${BASH_REMATCH[2]} tag(s) behind"
              else
                D_VER="${D_VER:+$D_VER; }behind the last tag known locally"
              fi ;;
            version:uncommitted)
              D_VER="${D_VER:+$D_VER; }the checkout is not the commit the project recorded (gitlink +): an upgrade not committed" ;;
            version:uninitialized)
              D_VER="${D_VER:+$D_VER; }the submodule is not initialized (gitlink -)" ;;
            file:absent) D_ABS+=("$d_p") ;;
            file:differs|file:stale|file:modified)
              # The record's remedy is matched, never printed.
              case "$d_r" in
                *'; its acceptance in '*' lapsed: '*) D_DIF+=("$d_p (its acceptance lapsed)") ;;
                *) D_DIF+=("$d_p") ;;
              esac ;;
            file:accepted) D_ACC+=("$d_p") ;;
            path:broken) d_broken ;;
            *:indeterminate)
              if [ -z "$D_INDET" ]; then
                d_cap "$d_p"; D_INDET="$D_CAPPED"
                d_cap "${d_r%%. *}"; D_INDET="$D_INDET: $D_CAPPED"
              fi ;;
          esac ;;
      esac
    done <<< "$DRIFT_OUT"
    if [ -n "$D_VER" ]; then
      DRIFT_LINES+=("$D_HEAD: the framework ($DRIFT_SHOWN): $D_VER. Run: $DRIFT_RUN")
    fi
    if [ "${#D_ABS[@]}" -gt 0 ] || [ "${#D_DIF[@]}" -gt 0 ]; then
      D_TXT=""
      if [ "${#D_ABS[@]}" -gt 0 ]; then d_list 3 "${D_ABS[@]}"; D_TXT="absent: $D_LIST"; fi
      if [ "${#D_DIF[@]}" -gt 0 ]; then d_list 3 "${D_DIF[@]}"; D_TXT="${D_TXT:+$D_TXT; }differ from the framework: $D_LIST"; fi
      DRIFT_LINES+=("$D_HEAD: $(( ${#D_ABS[@]} + ${#D_DIF[@]} )) of $D_FILES framework-managed file(s) to act on ($D_TXT). Run: $DRIFT_RUN, which tells a stale file (copy it) from a modified one (review it)")
    fi
    if [ "${#D_BRK[@]}" -gt 0 ]; then
      # Each item carries its own outcome, already cut: listed, not cut again.
      D_TXT=""; d_i=0
      for d_x in "${D_BRK[@]}"; do
        d_i=$((d_i + 1))
        [ "$d_i" -le 2 ] && D_TXT="${D_TXT:+$D_TXT, }$d_x"
      done
      [ "$d_i" -gt 2 ] && D_TXT="$D_TXT and $((d_i - 2)) more"
      # A guard that refuses every call can refuse this line's command too
      # (a Bash guard does): the remedy is then the Director's, from a
      # terminal (TROUBLESHOOTING.md entry C; DAILY_USE.md, Where a Human
      # Runs a Refused Command). Fixed words and the framework's path,
      # flattened as the command's own path is.
      D_TERM=""
      if [ "$D_REFUSES" -eq 1 ]; then
        a_flat "$DRIFT_SHOWN/Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md"
        D_TERM=" If such a guard refuses this command too, the Director runs it from a terminal and follows $A_FLAT, entry C."
      fi
      DRIFT_LINES+=("$D_HEAD: ${#D_BRK[@]} hook command(s) or core.hooksPath name a path that does not work: $D_TXT.$D_TERM Run: $DRIFT_RUN")
    fi
    if [ "${#D_ACC[@]}" -gt 0 ]; then
      d_list 3 "${D_ACC[@]}"
      D_ACCLINE="$D_HEAD: ${#D_ACC[@]} accepted ($D_LIST): a reviewed project edit, recorded in .ia-engineering/drift-accepted.tsv, not to act on. It lapses, and is to act on again, when the framework's file or the project's changes."
    fi
    if [ "$D_SUM" -eq 0 ]; then
      # Output cut short is not a result: nothing from it is shown.
      DRIFT_LINES=()
      D_ACCLINE=""
      DRIFT_ONCE="IA Engineering drift check: it gave no summary line, so nothing is reported (said once). Run it by hand: $DRIFT_RUN"
    elif [ "${#DRIFT_LINES[@]}" -eq 0 ] && [ -n "$D_ACT" ] && [ "$D_ACT" != 0 ]; then
      # A status this hook does not render is still never silence.
      DRIFT_LINES+=("$D_HEAD: $D_ACT item(s) to act on. Run: $DRIFT_RUN")
    elif [ "${#DRIFT_LINES[@]}" -eq 0 ] && [ -n "$D_INDET" ]; then
      DRIFT_ONCE="IA Engineering drift check: incomplete, $D_INDET (said once). Run: $DRIFT_RUN"
    fi
    return 0
  }

  DRIFT_TO=""
  if command -v timeout >/dev/null 2>&1; then DRIFT_TO=timeout
  elif command -v gtimeout >/dev/null 2>&1; then DRIFT_TO=gtimeout
  fi
  DRIFT_ONCE=""
  DRIFT_LINES=()
  D_ACCLINE=""
  # 1 once this session's run completed with a result, 2 once an earlier
  # background run's result was reported instead: either ends an episode.
  D_DONE=0
  D_BGV=0
  if [ -z "$DRIFT_TO" ]; then
    DRIFT_ONCE="IA Engineering drift check: not run at session start, no timeout command to bound it (said once). Run it by hand: $DRIFT_RUN"
  else
    DRIFT_ARGS=(--quick --format tsv)
    [ -n "$DRIFT_CACHE" ] && DRIFT_ARGS+=(--cache-dir "$DRIFT_CACHE")
    DRIFT_OUT="$(CDPATH='' cd -- "$BASE" 2>/dev/null && "$DRIFT_TO" -k 0.2 2.8 bash "$DRIFT_SH" "${DRIFT_ARGS[@]}" </dev/null 2>/dev/null)"
    DRIFT_RC=$?
    case "$DRIFT_RC" in
      0)
        D_HEAD="IA Engineering drift"
        d_result
        [ -z "$DRIFT_ONCE" ] && D_DONE=1 ;;
      124|137)
        D_OVER="IA Engineering drift check: not finished within its 3 s bound"
        D_BGNOTE="$D_OVER; it goes on in the background (5 min at most) and keeps its result for the next session (said once). To see it now: $DRIFT_FILL"
        if [ -z "$DRIFT_BG" ]; then
          # No cache to keep a result in: running it again would keep nothing.
          DRIFT_ONCE="$D_OVER, so nothing is reported (said once). Run it by hand: $DRIFT_RUN"
        else
          d_bg_load
          if [ "$D_BGV" -eq 1 ]; then
            # For want of this session's result, the last one a background
            # run kept: read and capped as a run's, and said to be older.
            D_HEAD="IA Engineering drift, as found by the background run an earlier session started (this session's check did not finish within 3 s)"
            d_result
            [ -z "$DRIFT_ONCE" ] && D_DONE=2
          fi
          case "$DRIFT_BGS" in
            running)
              # Still going: its result is for the next session.
              [ "$D_BGV" -eq 1 ] || DRIFT_ONCE="$D_BGNOTE" ;;
            ended|failed*)
              # No run kept a result since: said at every session, first.
              if [ "$DRIFT_BGS" = ended ]; then D_WHY="stopped before it finished"; else D_WHY="did not finish (exit ${DRIFT_BGS#failed })"; fi
              if [ "${#DRIFT_LINES[@]}" -gt 0 ]; then D_SO="so what is reported comes from an older run"; else D_SO="so nothing is reported"; fi
              DRIFT_LINES=("$D_OVER, and the background run an earlier session started $D_WHY, $D_SO; it is started again. Run it by hand, which keeps its result for the next session: $DRIFT_FILL" ${DRIFT_LINES[@]+"${DRIFT_LINES[@]}"})
              d_bg_start ;;
            *)
              [ "$D_BGV" -eq 1 ] || DRIFT_ONCE="$D_BGNOTE"
              d_bg_start ;;
          esac
        fi ;;
      *)
        DRIFT_ONCE="IA Engineering drift check: it failed (exit $DRIFT_RC), so nothing is reported (said once). Run it by hand: $DRIFT_RUN" ;;
    esac
  fi
  # At most three lines to act on, one per family, then the accepted line,
  # never cut by them.
  if [ "${#DRIFT_LINES[@]}" -gt 0 ] || [ -n "$D_ACCLINE" ]; then
    [ "${#DRIFT_LINES[@]}" -gt 0 ] && printf '%s\n' "${DRIFT_LINES[@]:0:3}"
    [ -n "$D_ACCLINE" ] && printf '%s\n' "$D_ACCLINE"
    echo
  fi
  if [ -n "$DRIFT_ONCE" ]; then
    drift_once "$DRIFT_ONCE"
  elif [ "$D_DONE" -ge 1 ]; then
    # A result reported: the next overrun or fault is said again.
    [ -n "$DRIFT_SAID" ] && [ -f "$DRIFT_SAID" ] && rm -f "$DRIFT_SAID" 2>/dev/null
    # This session's own result supersedes what a background run left.
    if [ "$D_DONE" -eq 1 ] && [ -n "$DRIFT_BG" ] && { [ -f "$DRIFT_BG" ] || [ -f "$DRIFT_BGV" ]; }; then
      rm -f "$DRIFT_BG" "$DRIFT_BGV" 2>/dev/null
    fi
  fi
fi

# --- Context alert threshold (WU-IAENG-380) ---------------------------------
# context-alert.sh --session-start prints a line only when the context alert
# would come after the estimated auto-compaction, or its threshold is not a
# number; otherwise nothing. Run here rather than from a SessionStart entry of
# its own, so the template keeps one SessionStart group. It reads only the
# environment, exits 0 on every path, and its stderr is dropped. Not on clear
# or compact (WU-IAENG-452): the runtime's environment is the one the
# session's startup or resume read, and that line asks to tell the Director
# once.
CTX_ALERT_SH="$HOOKS_DIR/context-alert.sh"
if [ "$SS_LIGHT" -eq 0 ] && [ -f "$CTX_ALERT_SH" ]; then
  CTX_WARN="$(bash "$CTX_ALERT_SH" --session-start </dev/null 2>/dev/null)"
  [ -n "$CTX_WARN" ] && printf '%s\n\n' "$CTX_WARN"
fi

echo "Rules enforced by hooks in this session (Adapters/ai-runtimes/claude-code/hooks/): no escape hatch in shell commands (Standards/GIT_STANDARD.md), no inline lint/test suppression in code (Standards/CODE_QUALITY_STANDARD.md), no stopping with uncommitted tracked changes unexplained (Core/AGENT_CONDUCT.md, Reporting Contract). Every Work Unit ends with a Work Unit Report (Templates/WORK_UNIT_REPORT.md) — a bare Done is a failed Work Unit."
exit 0
