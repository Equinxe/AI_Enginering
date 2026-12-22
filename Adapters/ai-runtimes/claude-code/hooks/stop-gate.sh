#!/usr/bin/env bash
# IA Engineering — Claude Code Stop hook
#
# Mechanically enforces the end of Core/AGENT_CONDUCT.md's Reporting Contract:
# a session does not end with tracked changes left uncommitted and unexplained.
# A Work Unit is one commit; uncommitted work at stop is either a Work Unit
# that was not finished or one that was finished and not recorded — both are
# what the Work Unit Report exists to make visible.
#
# LOOP GUARD: Claude Code sets stop_hook_active=true when the model is
# continuing *because* a Stop hook blocked it. The hook then exits 0 and says
# nothing, so the model gets exactly one continuation to commit or to state,
# in its final message, why the changes stay uncommitted. Without the guard
# the session could never end. The guard applies to every block AND every
# reminder below, including the SESSION_STATE gate — one continuation total,
# not one per condition. It is read where the hook is about to block or
# remind (yield_to_loop_guard), not first: the path most stops take, a clean
# tree and a current SESSION_STATE, says nothing, so it never needs the
# guard, and reading it there cost a jq process on every stop (PROCESSES ARE
# THE COST, below).
#
# SESSION_STATE GATE (Director-approved 24 Sep): this is the one place this
# repository's own measured failure — a SESSION_STATE.md whose "_Last
# updated:" header read 15 days stale while the body kept being edited, with
# nothing at session end saying so — gets a mechanical answer. Checked only
# once the tracked-changes gate above has passed (a clean tree), and only
# when the file EXISTS: if SESSION_STATE.md is older than HEAD's last
# commit, this BLOCKS the stop (exit 2) so the agent updates it itself
# before the session ends. Updating it creates no commit — it is gitignored
# — so this cannot loop on its own; the stop_hook_active guard still applies
# if something else keeps the session from ending. If the file does not
# exist, this gate does not block forever waiting for one: it leaves a
# non-blocking reminder pointing at Templates/SESSION_STATE.md, because a
# project that has never created the file is a different condition than one
# whose file went stale, and treating them the same would block every
# no-state project on every stop. When HEAD's commit time is AFTER the
# system clock (clock skew, or a deliberately future-dated commit), this
# gate does not compare mtime against it at all: it prints the same
# fail-safe "cannot verify" message as a missing mtime or a git error and
# does not block. A first pass instead clamped HEAD's time at "now" and
# kept comparing — which looked fixed but was not, because "now" is re-read
# live on every invocation while SESSION_STATE's mtime stays fixed at
# whatever moment it was actually touched: real time moving forward, with
# no edit at all, silently re-opened the block a second later. Treating a
# future HEAD_TS as unusable is the same fail-safe posture this gate
# already takes when it cannot read a value at all — it just cannot verify.
#
# BEFORE THE ADOPTION COMMIT (WU-IAENG-470, issue #570). The installation
# leaves the framework's import (.gitmodules and the submodule, or a copy)
# staged and uncommitted on purpose, until the adoption commit. The first
# adopter of v0.0.16 had this gate block seven stops in seven turns of its
# first hour, the same justification rewritten each time. So tracked changes
# do not block, and one line gives their count, only while both of these
# hold:
#   (a) every tracked change is the import itself: each line of git status is
#       the framework's directory (inside the project) or a path below it,
#       staged as an addition with nothing unstaged, or .gitmodules staged
#       (added, or modified), and at least one line is the framework's;
#   (b) HEAD's tree does not hold the framework. When the framework's own
#       path is staged as an addition (a submodule), the status proves it.
#       Otherwise git ls-files runs once: the index entries under the
#       framework's directory must be exactly the staged additions, so HEAD
#       has none of them (a HEAD entry would be listed unchanged, or show as
#       a change that (a) refuses). A repository with no commit has none.
# Any other line, a project file, an unstaged change, a framework that HEAD
# already holds (a vendored copy upgraded with new files), keeps the block
# and its message. So the lift lets through the import and nothing else,
# whatever the repository's history or configuration; the framework's own
# repository, where the framework is the project, never lifts. The shell
# decides (a) before any process: a dirty stop with a project change starts
# nothing new.
#
# ADVISORY BY DESIGN for everything else: this hook does not know whether a
# Work Unit Report was written (it lives in a PR body or a named file). It
# reminds; it blocks only on the two conditions it can verify.
#
# PROCESSES ARE THE COST (WU-IAENG-410, issue #351). On Windows every
# command this hook starts is a process creation, and under parallel agents
# that, not the hook's own work, is its latency: 29 processes per call,
# p95 16 s and p99 26 s in production
# (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md). A Stop hook that reaches
# its timeout is cancelled and the session ends unchecked; "onFailure" has
# no effect on Stop, so being fast is this gate's only protection against
# its own timeout. On the common path the hook therefore starts cat (lib.sh),
# git status, date and git log, and nothing else: lib.sh is found without
# dirname, git rev-parse runs in two cases only: when git status fails (the
# same decision: git status fails outside a work tree), and, once, when
# SESSION_STATE.md does not exist, to tell a project with no commit yet
# (#589 item 2), so that path adds one process; the clock is bash's own,
# the mtime and HEAD's time are read through lib.sh's by-name helpers, with
# no subshell around them, and the loop guard is read only before the hook
# says something.
# tests/run.sh holds the budget.

# This hook's own directory, never the working directory (issue #344). It is
# taken from $0 when $0 holds a / or \, because the environment cannot set $0.
# A bare $0 means bash found the hook through PATH or in the working
# directory, where dirname "$0" would name the working directory; then
# BASH_SOURCE[0], the path bash found, is used. BASH_SOURCE is not taken first
# because bash 5.3 imports it from the environment (SEC-IAENG-400-01). Both
# separators count, as Git Bash's dirname reads both.
HOOKS_DIR="$0"
case "$HOOKS_DIR" in */*|*\\*) ;; *) HOOKS_DIR="${BASH_SOURCE[0]}" ;; esac
case "$HOOKS_DIR" in
  */*|*\\*) HOOKS_DIR="${HOOKS_DIR%[/\\]*}" ;;
  *) HOOKS_DIR=. ;;
esac
# shellcheck source=lib.sh
. "$HOOKS_DIR/lib.sh"

# yield_to_loop_guard — exits 0, silently, on the continuation a block gave.
# Called before every block and every reminder; see LOOP GUARD above.
yield_to_loop_guard() {
  [ "$(iaeng_bool '.stop_hook_active')" = "true" ] && exit 0
  return 0
}

BASE="${CLAUDE_PROJECT_DIR:-.}"
CHANGES="$(git -C "$BASE" status --porcelain --untracked-files=no 2>/dev/null)" \
  || git -C "$BASE" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || exit 0

# pre_adoption — true only while every tracked change is the framework's
# import and HEAD does not hold the framework: (a) and (b) of BEFORE THE
# ADOPTION COMMIT above. (a) is the shell's, on the status already read. A
# framework outside the project, the project itself, or none found gives a
# path git status never lists, so no line is the framework's and it is false.
# (b) needs git only when no line is the framework's own path. The listing
# ends with a newline, as each wanted path does, so it never equals an empty
# want (only .gitmodules staged), and a git error, which lists nothing, is
# false too.
pre_adoption() {
  local root="" rel line self=0 want="" out
  iaeng_framework_root_to root
  rel="${root#"$BASE"/}"
  while IFS= read -r line; do
    case $line in
      "A  $rel") self=1 ;;
      "A  $rel/"*) want+="${line#A  }"$'\n' ;;
      "A  .gitmodules"|"M  .gitmodules") ;;
      *) return 1 ;;
    esac
  done <<< "$CHANGES"
  [ "$self" -eq 1 ] && return 0
  out="$(git -C "$BASE" ls-files -- "$rel" 2>/dev/null)"
  [ "$out"$'\n' = "$want" ]
}

if [ -n "$CHANGES" ] && pre_adoption; then
  yield_to_loop_guard
  N="${CHANGES//[!$'\n']/}"
  echo "iaeng: stop gate — not blocking: $(( ${#N} + 1 )) tracked change(s) uncommitted, all of them the framework's import (its directory, .gitmodules) staged, and the framework is not yet committed: this is the installation, left uncommitted on purpose until the adoption commit. Any other uncommitted tracked change blocks the stop." >&2
  exit 0
fi

if [ -n "$CHANGES" ]; then
  yield_to_loop_guard
  {
    echo "iaeng: stop gate — tracked files have uncommitted changes:"
    printf '%s\n' "$CHANGES" | head -20 | sed 's/^/  /'
    echo "  One Work Unit is one commit (Standards/COMMIT_STANDARD.md), and a Work Unit ends with its"
    echo "  Work Unit Report (Templates/WORK_UNIT_REPORT.md). Either commit — with the Work Unit: and"
    echo "  Employee: trailers — or state explicitly in your final message why these changes remain"
    echo "  uncommitted and what the Director must decide. Then stop. Update .ia-engineering/SESSION_STATE.md"
    echo "  (absolute date) if the project's state changed."
  } >&2
  exit 2
fi

# --- SESSION_STATE freshness gate — see header comment ----------------------
STATE="$BASE/.ia-engineering/SESSION_STATE.md"
if [ -f "$STATE" ]; then
  # lib.sh's by-name forms: no subshell around each helper. Each sets an
  # empty value when it cannot read a non-negative integer.
  iaeng_file_mtime_to STATE_MTIME "$STATE"
  iaeng_head_commit_time_to HEAD_TS "$BASE"
  iaeng_now_to NOW
  if [ -n "$STATE_MTIME" ] && [ -n "$HEAD_TS" ] && [ -n "$NOW" ]; then
    if [ "$HEAD_TS" -gt "$NOW" ]; then
      # HEAD's commit is dated after the system clock: clock skew, or a
      # deliberately future-dated commit. The comparison partner itself
      # cannot be trusted, so this is treated exactly like the "could not
      # determine" branch below — warn, do not block — rather than blocked
      # or silently passed.
      yield_to_loop_guard
      HEAD_CDATE="$(git -C "$BASE" log -1 --format=%cd 2>/dev/null)"
      echo "iaeng: stop gate — HEAD's last commit is dated after the system clock ($HEAD_CDATE vs. $(date 2>/dev/null)) — cannot verify whether SESSION_STATE.md is current; not blocking on it. Verify by hand." >&2
    elif [ "$STATE_MTIME" -lt "$HEAD_TS" ]; then
      yield_to_loop_guard
      BEHIND="$(git -C "$BASE" rev-list --count --since="@$STATE_MTIME" HEAD 2>/dev/null)"
      HEAD_CDATE="$(git -C "$BASE" log -1 --format=%cd 2>/dev/null)"
      {
        echo "iaeng: stop gate — .ia-engineering/SESSION_STATE.md is behind the repository"
        if [ -n "$BEHIND" ] && iaeng_is_int "$BEHIND"; then
          echo "  ($BEHIND commit(s) have landed since it was last saved)."
        fi
        if [ -n "$HEAD_CDATE" ]; then
          echo "  HEAD's last commit is dated: $HEAD_CDATE (vs. system clock: $(date 2>/dev/null))."
        fi
        echo "  Update it now, then stop: an absolute date in the _Last updated: header, and"
        echo "  rewrite \"Where the Project Stands\" and \"Next Step\" as a snapshot of where things"
        echo "  stand right now — not a new log entry (Templates/SESSION_STATE.md). This does not"
        echo "  create a commit — the file is gitignored — so this gate cannot loop on it."
      } >&2
      exit 2
    fi
  else
    # Fail safe: a git error or an unreadable mtime/clock must not turn into
    # a false block. Warn — do not block — and let the session end.
    yield_to_loop_guard
    echo "iaeng: stop gate — could not determine whether SESSION_STATE.md is current (mtime, HEAD commit time, or system clock unavailable); not blocking on it. Verify by hand." >&2
  fi
else
  yield_to_loop_guard
  ROOT="$(iaeng_framework_root || true)"
  if [ -n "$ROOT" ]; then
    # A command that runs as printed from the project root (issue #417): the
    # path from the project root when the framework is inside it, quoted only
    # when it holds a character a shell reads specially. The absolute path
    # printed bare split at the space of a path such as C:/Users/<my name>/...
    # and exited 127. Parameter expansion only: no process on this path.
    # Every control character, the C1 pairs too, becomes a space, read byte
    # by byte as session-start.sh's a_flat reads them.
    helper_word() {
      local LC_ALL=C c1=$'\xc2' q="'" e="'\\''" p="$1"
      case "$p" in "$BASE"/*) p="./${p#"$BASE"/}" ;; esac
      p="${p//[[:cntrl:]]/ }"
      p="${p//"$c1"[$'\x80'-$'\x9f']/ }"
      case "$p" in *[!A-Za-z0-9_./:=,+@%-]*) p="$q${p//"$q"/"$e"}$q" ;; esac
      HELPER="$p"
    }
    helper_word "$ROOT/Adapters/scripts/create-session-state.sh"
    HELPER="from the project root, run $HELPER"
  else
    HELPER="run the framework's Adapters/scripts/create-session-state.sh"
  fi
  # No commit yet (#589 item 2): that command refuses until the first
  # commit, so the line says what session-start.sh item 2 says there. One
  # git process, on this path only.
  if git -C "$BASE" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    echo "iaeng: SESSION_STATE.md does not exist — not blocking, but create it before the next session resumes (Core/AGENT_CONDUCT.md, Read First): $HELPER, which writes the Template block of Templates/SESSION_STATE.md with today's date." >&2
  else
    echo "iaeng: SESSION_STATE.md does not exist — not blocking. This project has no commit yet, and the command that creates it refuses before the first commit, so do not create it now. The installation writes it (setup-project-bootstrap.sh); otherwise it comes after the adoption commit: then, $HELPER, which writes the Template block of Templates/SESSION_STATE.md with today's date." >&2
  fi
fi

exit 0
